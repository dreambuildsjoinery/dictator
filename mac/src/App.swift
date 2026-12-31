import AppKit
import ApplicationServices

// The text we put in a box, and its versions.
final class Session {
    var place: Place, original: String, current: String
    var active: String?                 // tone name, or nil for the words as said
    var replyTo: String?                // the selected message this answers
    var picked = false                  // text you selected yourself
    var untouched = false               // it is still selected, nothing swapped yet
    var lead = "", trail = ""           // spaces around the selected words
    var suggested = false               // a reply worked out from the conversation
    var composed = false                // written by Gemini, not dictated
    var baseTone: String?, picture: Data?, versions: [String: String] = [:]
    init(_ p: Place, _ o: String, _ c: String? = nil, picture: Data? = nil) { place = p; original = o; current = c ?? o; self.picture = picture }
    func wrap(_ t: String) -> String { lead + t + trail }
}

final class Begin { var selected = "", place = Place(), at = Anchor(), mouse = CGPoint.zero, picture: Data?, half: Typist? }

@MainActor final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    enum State { case idle, pending, talking, explaining, working, tones, message, placing, reading }
    let suggestName = "Suggest reply"

    let hooks = Hooks(), rec = Recorder(), bar = Bar()
    private var status: NSStatusItem!, lookItem: NSMenuItem!, holdTimer: Timer?, hideTimer: Timer?
    private(set) var state = State.idle
    private var session: Session?, live: Live?, typist: Typist?
    private var talked = 0.0, stopped = 0.0, lastDraft = "", steady = "", seen = -1, looking = false, lookedAt = 0.0
    private var starting: Task<Begin, Never>?, started: Begin?
    private var adding = false          // this dictation continues the last one
    private var pressedAt = 0.0         // when you really pressed, also when the Mac is busy
    private var downAt = 0.0, workers: [Task<Void, Never>] = []
    private var job = 0                 // goes up each time, so late answers are ignored
    private var lastText = "", again: (() async throws -> Void)?
    private var lastCheck = -1e9, lastUse = -1e9
    private var updated: Bool { CommandLine.arguments.contains("--updated") }

    func applicationDidFinishLaunching(_ n: Notification) {
        bar.loudness = { [unowned self] in reader?.level ?? rec.level }
        bar.seconds = { [unowned self] in reader?.seconds ?? clockNow() - talked }
        bar.readAt = { [unowned self] in readEnded ? 1e9 : reader?.at ?? 0 }
        bar.tick = { [unowned self] in eachFrame() }
        rec.heard = { [weak self] b, p in self?.ears.get()?.push(b, p) }
        Input.holding = { [hooks] in hooks.holding }
        hooks.down = { [weak self] t in DispatchQueue.main.async { self?.pressedAt = t; self?.buttonDown() } }
        hooks.up = { [weak self] in DispatchQueue.main.async { self?.buttonUp() } }
        hooks.spoiled = { [weak self] in DispatchQueue.main.async { guard let me = self else { return }; me.typist?.touched = true; if me.state == .pending || me.state == .explaining { me.stop() } } }
        hooks.typed = { [weak self] in DispatchQueue.main.async { guard let me = self else { return }; me.typist?.touched = true; if [.tones, .message, .placing].contains(me.state) { me.close() } } }
        hooks.clicked = { [weak self] p in DispatchQueue.main.async {
            guard let me = self, !me.bar.holds(p) else { return }
            me.typist?.touched = true
            if me.state == .placing { me.placeReply() } else if me.state == .tones || me.state == .message { me.close() }
        } }
        useKeys(); hooks.start()

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let i = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in      // the same five lines as the app's icon
            NSColor.black.setStroke()
            for (x, h) in [(2.5, 4.0), (5.75, 9.0), (9.0, 14.0), (12.25, 7.0), (15.5, 4.0)] { let p = NSBezierPath(); p.lineWidth = 1.8; p.lineCapStyle = .round; p.move(to: NSPoint(x: x, y: 9 - h / 2)); p.line(to: NSPoint(x: x, y: 9 + h / 2)); p.stroke() }
            return true
        }
        i.isTemplate = true; status.button?.image = i; status.button?.toolTip = "Dictator " + Updater.short; status.button?.setAccessibilityLabel("Dictator")
        let m = NSMenu(); m.delegate = self
        func item(_ t: String, _ a: Selector) -> NSMenuItem { let i = NSMenuItem(title: t, action: a, keyEquivalent: ""); i.target = self; m.addItem(i); return i }
        _ = item("Settings", #selector(openSettings)); _ = item("Copy last text", #selector(copyLast)); lookItem = item("Look at my conversation", #selector(flipLook))
        _ = item("Check for updates", #selector(checkAsked)); m.addItem(.separator()); _ = item("Close Dictator", #selector(quitNow))
        status.menu = m
        NSApp.mainMenu = editMenu()

        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.everySecond() } }
        if updated { Updater.sayReady() }
        Updater.cleanUp()
        if Settings.firstRun || Settings.secret.isEmpty || !AXIsProcessTrusted() { openSettings() }
        SelfTest.start(self)
    }

    // Without this, Command + V does not work in the Settings window.
    private func editMenu() -> NSMenu {
        let main = NSMenu(), top = NSMenuItem(), app = NSMenuItem(), e = NSMenu(title: "Edit"), a = NSMenu()
        a.addItem(withTitle: "Close window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"); app.submenu = a
        for (t, s, k) in [("Undo", Selector(("undo:")), "z"), ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")] { e.addItem(withTitle: t, action: s, keyEquivalent: k) }
        top.submenu = e; main.addItem(app); main.addItem(top); return main
    }

    private func everySecond() {
        if !hooks.running && AXIsProcessTrusted() { hooks.start(); panel?.model.refresh() }
        if Updater.waiting && state == .idle && panel == nil && clockNow() - lastUse > 20 { leave(); return }
        if Settings.data.autoUpdate && !Updater.waiting && clockNow() - lastCheck > 3600 { lastCheck = clockNow(); Task { _ = await Updater.check(false) } }
    }

    func menuNeedsUpdate(_ m: NSMenu) { lookItem.state = Settings.data.lookAtConversation ? .on : .off }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool { openSettings(); return false }
    @objc private func copyLast() { if !lastText.isEmpty { Input.copy(lastText) } }
    @objc private func flipLook() { Settings.data.lookAtConversation.toggle(); try? Settings.save(); if Settings.data.lookAtConversation { CGRequestScreenCaptureAccess() }; panel?.model.load() }
    @objc private func checkAsked() { openSettings(); panel?.model.checkUpdate() }
    @objc private func quitNow() { Updater.forget(); NSApp.terminate(nil) }
    private func leave() { NSStatusBar.system.removeStatusItem(status); Task { await Updater.swap(); NSApp.terminate(nil) } }

    private(set) var panel: SettingsPanel?
    @objc func openSettings() {
        if panel == nil { panel = SettingsPanel(self) { [weak self] in self?.panel = nil; self?.useKeys() } }
        NSApp.activate(ignoringOtherApps: true); panel?.window.makeKeyAndOrderFront(nil)
    }
    func useKeys() { hooks.use([Settings.data.button1, Settings.data.button2].compactMap(Hotkey.parse)) }
    func updateChecked() { lastCheck = clockNow() }

    // The recorder runs on another thread, so it gets the live words through this.
    private final class Ears: @unchecked Sendable { private let l = NSLock(); private var v: Live?; func get() -> Live? { l.lock(); defer { l.unlock() }; return v }; func set(_ x: Live?) { l.lock(); v = x; l.unlock() } }
    private let ears = Ears()

    // ---------- while you talk ----------

    // Runs on every screen refresh while you talk.
    private func eachFrame() {
        if state == .reading { readFrame(); return }
        guard [.pending, .talking, .explaining].contains(state) else { return }
        let time = clockNow() - talked
        if time > 570 { finish(); return }          // Google's live limit is ten minutes
        guard let l = live, !l.failed else { bar.say("", 0, "Listening. The words come when you stop"); return }
        if l.version != seen {
            seen = l.version
            let (done, draft) = l.read
            steady = Words.steady(lastDraft, draft); lastDraft = draft
            let flat = done.replacingOccurrences(of: "\n", with: " "), all = Words.join(flat, draft); var solid = Words.join(flat, steady)
            if !all.hasPrefix(solid) { solid = flat }
            // only the last part fits in the bar
            var from = 0; let a = Array(all)
            if a.count > 260 { from = (a.count - 200) / 60 * 60; while from > 0 && a[from - 1] != " " { from -= 1 } }
            bar.say(String(a[from...]), max(0, solid.count - from), "")
            if let t = typist {
                t.aim(solid)
                // A sentence just settled and differs from the draft in the box: correct it now.
                if draft.isEmpty && t.changed && state == .talking && !t.isBusy && t.place.inFront && !Input.modifierHeld() { t.mend(flat) }
            }
        } else if seen <= 0 { bar.say("", 0, "Listening") }
        if state == .talking, let t = typist {
            t.step(hurry: false)
            if !looking && time - lookedAt > 0.35 {     // follow the text as it grows
                looking = true; lookedAt = time
                Task { let a = await Focus.find(); if state == .talking && typist === t && t.place.inFront { bar.moved(a) }; looking = false }
            }
        }
    }

    private func startLive() {
        lastDraft = ""; steady = ""; seen = -1; lookedAt = 0; typist = nil; live = nil; ears.set(nil)
        if !Live.available { return }
        let l = Live(); live = l; ears.set(l); l.start(Settings.secret, Settings.shared, Settings.data.words)
    }
    private func dropLive(_ erase: Bool) {
        live?.abort(); live = nil; ears.set(nil)
        let t = typist; typist = nil
        guard erase, let t else { return }
        erasing = Task { await t.mending?.value; if !t.typed.isEmpty && !t.touched && !t.broken && t.place.inFront { await t.mend("")?.value } }
    }
    private var erasing: Task<Void, Never>?

    // ---------- the button ----------

    func buttonDown() {
        if state == .talking { finish(byButton: true); return }
        guard [.idle, .tones, .message, .placing, .reading].contains(state) else { return }
        if state == .reading { stopReading(); bar.dismiss() }
        if Settings.secret.isEmpty { openSettings(); return }
        adding = state == .tones && session.map { !$0.composed && !$0.picked && $0.place.inFront } ?? false
        begin(.pending, over: false)
        holdTimer?.invalidate()
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in MainActor.assumeIsolated { guard let me = self, me.state == .pending, me.hooks.isDown else { return }; me.state = .explaining; me.showListening() } }
    }

    private func begin(_ s: State, over: Bool) {
        hideTimer?.invalidate(); lastUse = clockNow(); downAt = over ? -1e9 : pressedAt
        newJob(); startLive()
        do { try rec.start(Settings.data.microphone) }
        catch { dropLive(false); bar.place(Anchor(), Focus.mouse); let e = error as? GeminiError; say(e?.message ?? "I can't use the microphone.", e?.badKey == true ? "Settings" : nil); return }
        state = s; talked = clockNow()
        let mine = job, more = adding
        started = nil
        let t = Task { await prepare(more, over) }; starting = t
        Task {
            let at = await t.value
            if mine != job { return }
            started = at
            if at.selected.isEmpty { Beep.play(true) }
            if state == .talking && takeSelected() { return }
            if [.pending, .talking, .explaining].contains(state) { showListening() }
        }
    }

    // "Dictate instead" on selected text: your words replace the selection.
    private func dictateOver() { adding = false; begin(.talking, over: true) }

    func buttonUp() {
        holdTimer?.invalidate()
        if state == .pending { state = .talking; if !takeSelected() { showListening() } } else if state == .explaining { finish() }
    }

    // Text was selected when you pressed: offer tones for it instead of listening.
    private func takeSelected() -> Bool {
        guard let at = started, !at.selected.isEmpty else { return false }
        _ = rec.stop(); dropLive(false); newJob()
        let all = at.selected, s = Session(at.place, all.trimmed, all); s.picked = true; s.untouched = true
        s.lead = String(all.prefix { $0.isWhitespace }); s.trail = String(all.reversed().prefix { $0.isWhitespace }.reversed())
        session = s; adding = false
        Task { await showTones(false) }
        return true
    }

    // Puts the cursor in the box under the mouse and notes where everything is.
    private func prepare(_ more: Bool, _ over: Bool) async -> Begin {
        let s = Begin(); s.mouse = Focus.mouse; var more = more
        let front = Focus.mouseInFront(s.mouse) || bar.holds(s.mouse)
        s.place = await Focus.front()
        if !over && front {     // look before any click, because a click would unselect it
            var sel = await Focus.selected()
            if sel == nil { sel = await Focus.copyIsSafe(s.place) ? await Input.peek() : "" }
            if (sel ?? "").trimmed.count > 1 { s.selected = sel!; adding = false; more = true }
        }
        if !more && !over && Settings.data.clickIntoBox, await Focus.shouldClick(s.mouse) { Input.click(s.mouse); await pause(150); s.place = await Focus.front() }
        s.at = await Focus.find()
        if Settings.data.lookAtConversation && !s.at.password { s.picture = await Focus.picture(s.place) }
        if !s.selected.isEmpty || over { s.at.needSpace = false }
        bar.place(s.at, s.mouse)
        return s
    }

    private func showListening() {
        guard let at = started else { return }
        if state == .explaining { bar.listen("Say what you want to write, then let go", []); return }
        if state == .talking && typist == nil && Settings.data.typeLive && live != nil {
            typist = Typist(at.place, adding ? (session?.current.hasSuffix("\n") == true ? "" : " ") : at.at.needSpace ? " " : "")
        }
        var c: [Chip] = []
        if Settings.data.lookAtConversation { c.append(Chip(suggestName) { [unowned self] in suggest() }) }
        c.append(Chip("Done", strong: true) { [unowned self] in finish() }); c.append(Chip(close: { [unowned self] in stop() }))
        bar.listen("", c)
    }

    private func newJob() { job += 1; workers.forEach { $0.cancel() }; workers = [] }
    private var closer: Chip { Chip(close: { [unowned self] in close() }) }

    func close() { stopReading(); lastUse = clockNow(); dropLive(false); newJob(); hideTimer?.invalidate(); state = .idle; session = nil; again = nil; bar.dismiss() }
    func stop() {       // the X while listening
        if [.pending, .talking, .explaining].contains(state) { holdTimer?.invalidate(); _ = rec.stop(); dropLive(true) }
        close()
    }

    // ---------- turning speech into text ----------

    func finish(byButton: Bool = false) {
        guard [.talking, .explaining, .pending].contains(state) else { return }
        let explain = state == .explaining, twice = !explain && byButton && pressedAt - downAt < 0.6, mine = job
        holdTimer?.invalidate(); state = .working
        let sound = rec.stop(), peak = rec.peak
        Beep.play(false)
        run { [self] in
            guard let at = await starting?.value, mine == job else { return }
            if twice {          // two quick presses: suggest a reply
                dropLive(true)
                if Settings.data.lookAtConversation { runSuggest(at, nil) } else { close() }
                return
            }
            if peak < 150 { dropLive(true); say("I didn't hear anything. Check your microphone in Settings.", nil); return }
            // The live words are nearly all here already, so this is quick.
            let typing = typist; var heard: String?
            if let l = live {
                bar.display(explain ? "Writing it for you" : "Finishing", dots: true, [closer])
                heard = await l.finish(); await typing?.mending?.value
                if mine != job { return }
                live = nil; typist = nil; ears.set(nil)
            }
            if let h = heard, !explain { try await putLive(at, h, typing); return }
            if heard == nil, let t = typing, !t.typed.isEmpty { at.half = t }       // live broke off: swap in the full version
            let flac = await Task.detached { Flac.encode(sound, Recorder.rate) }.value
            if mine != job { return }
            let work = { [self] in
                working(explain ? "Writing it for you" : "Writing it down")
                let me = job, tone = Settings.defaultTone
                let text = explain ? try await Gemini.compose(flac, heard, tone, at.picture) : try await Gemini.dictate(flac)
                if me != job { return }
                if text.isEmpty { say("I didn't hear any words.", nil); return }
                if explain { try await putNew(at, text, tone, at.picture) } else { try await putDictated(at, text) }
            }
            again = work; try await work()
        }
    }

    private func working(_ what: String) { state = .working; bar.display(what, dots: true, [closer]) }

    private func run(_ work: @escaping () async throws -> Void) {
        let mine = job; again = work
        workers.append(Task {
            do { try await work() }
            catch is CancellationError {}
            catch let e as GeminiError { if mine == job { say(e.message, e.badKey ? "Settings" : "Try again") } }
            catch { Log.write("\(error)"); if mine == job { say("Something went wrong. Your last text is under Copy last text in the menu at the top.", "Try again") } }
        })
    }

    // The words are already in the box. Make sure they are all right, then offer the tones.
    private func putLive(_ at: Begin, _ said: String, _ typing: Typist?) async throws {
        let mine = job; var text = said
        guard let typing else { try await putDictated(at, text); if mine == job { proofread() }; return }
        state = .working; lastText = text
        typing.aim(text)
        if !(await Input.bringBack(typing.place)) { noPlace(); return }
        await Input.modifiersUp(); await typing.settle()
        if mine != job { return }
        if typing.typed != typing.target {
            Input.copy(text)
            say(typing.touched ? "You moved the cursor, so I stopped typing. The full text is copied." : "This box changed what I typed. The correct text is copied, so you can paste it.", nil); return
        }
        let typed = typing.typed
        if adding, let s = session {
            let sep = s.current.hasSuffix("\n") ? "" : " ", same = s.current == s.original
            s.original += sep + text; s.current += sep + typed; s.versions = [:]
            if !same { s.active = "" }
            text = same ? s.original : s.current
        } else { session = Session(typing.place, text, typed, picture: at.picture) }
        guard let s = session else { return }
        if s.current != text && text.contains("\n") {       // line breaks are pasted, because Enter could send your message
            if try await Input.replace(s.place, s.current, text) { s.current = text }
            if mine != job { return }
        }
        await showTones(true)
        if mine == job { proofread() }
    }

    // A last look at the whole text while you are already free to go on.
    private func proofread() {
        guard let s = session, s.active == nil, s.original.words.count >= 5 else { return }
        let mine = job, was = s.original
        workers.append(Task {
            guard let better = try? await Gemini.proofread(was), mine == job, state == .tones, session === s, s.current == was else { return }
            state = .working
            let ok = (try? await Input.replace(s.place, s.current, better)) == true
            if ok { s.original = better; s.current = better; lastText = better; s.versions = [:] }
            if mine == job { await showTones(ok) }
        })
    }

    private func putDictated(_ at: Begin, _ text: String) async throws {
        if let h = at.half {
            at.half = nil
            if !h.touched && !h.broken, try await Input.replace(h.place, h.typed, text) { lastText = text; session = Session(h.place, text, picture: at.picture); await showTones(true); return }
        }
        if adding, let s = session {
            let sep = s.current.hasSuffix("\n") ? "" : " "; lastText = s.current + sep + text
            if !(try await Input.insert(s.place, sep + text)) { noPlace(); return }
            let same = s.current == s.original
            s.original += sep + text; s.current += sep + text; s.versions = [:]
            if !same { s.active = "" }          // part old tone, part plain
        } else {
            lastText = text; session = Session(at.place, text, picture: at.picture)
            if !(try await Input.insert(at.place, (at.at.needSpace ? " " : "") + text)) { noPlace(); return }
        }
        await showTones(true)
    }

    private func putNew(_ at: Begin, _ text: String, _ tone: Tone, _ picture: Data?, suggested: Bool = false) async throws {
        lastText = text
        let s = Session(at.place, text, picture: picture); s.composed = true; s.suggested = suggested; s.baseTone = tone.name; s.active = tone.name; session = s
        if !(try await Input.insert(at.place, (at.at.needSpace ? " " : "") + text)) { noPlace(); return }
        await showTones(true)
    }
    private func noPlace() { Input.copy(lastText); say("That window is gone, so I copied the text. Press Command + V where you want it.", nil) }

    // ---------- tones ----------

    private func showTones(_ move: Bool) async {
        let mine = job; guard let s = session else { return }
        let huge = s.picked && s.original.count > 12000         // only reading makes sense for this much
        if move { let a = await Focus.find(); if mine != job { return }; if !a.caret.isNull || !a.box.isNull { bar.place(a, Focus.mouse) } }
        state = .tones
        var c: [Chip] = []
        if !huge {
            if !s.composed { c.append(Chip(s.picked ? "As it was" : "As I said it", active: s.active == nil) { [unowned self] in change(nil) }) }
            for t in Settings.tones { c.append(Chip(t.name, active: s.active == t.name) { [unowned self] in change(t) }) }
        }
        if s.picked && s.untouched {
            let message = s.original
            c.append(Chip("Read it") { [unowned self] in if state == .tones { readAloud(message, false) } })
            c.append(Chip("Read a summary") { [unowned self] in if state == .tones { readAloud(message, true) } })
            if !huge {
                c.append(Chip(suggestName) { [unowned self] in if state == .tones { answerSelected(message, nil) } })
                c.append(Chip("Dictate instead") { [unowned self] in dictateOver() })
            }
        }
        if s.suggested { c.append(Chip("Another idea") { [unowned self] in suggestAgain() }) }
        else if !s.composed && s.picture != nil { c.append(Chip(suggestName, active: s.active == suggestName) { [unowned self] in suggestAgain() }) }
        c.append(closer); bar.display("", c)
    }

    private func change(_ tone: Tone?) {
        guard state == .tones, let s = session, s.active != tone?.name else { return }
        newJob()
        run { [self] in
            let mine = job; let next: String
            if let tone, !(s.composed && tone.name == s.baseTone) {
                if let v = s.versions[tone.name] { next = v }
                else {
                    working(tone.name); next = try await Gemini.rewrite(s.original, tone)
                    if mine != job { return }
                    if next.isEmpty { throw GeminiError("Gemini sent back nothing. Try again.") }
                    s.versions[tone.name] = next
                }
            } else { next = s.original }
            state = .working; try await swap(s, next, tone?.name, mine)
        }
    }

    private func swap(_ s: Session, _ next: String, _ name: String?, _ mine: Int) async throws {
        lastText = next
        if s.untouched, !(await Focus.canType(true)) {
            if mine != job { return }                       // you selected text that cannot be changed, like someone's message
            waitingFor = nil; waitingTone = Settings.tones.first { $0.name == name } ?? Settings.defaultTone; holdUp(next, nil); return
        }
        let full = s.wrap(next), ok = s.untouched ? try await Input.replaceSelected(s.place, s.current, full) : try await Input.replace(s.place, s.current, full)
        if !ok { Input.copy(next); say(s.untouched ? "The text is no longer selected. The new version is copied." : "Your text changed, so I left it alone. The new version is copied.", nil); return }
        s.current = full; s.active = name; s.untouched = false
        if mine == job { await showTones(true) }
    }

    // ---------- suggested replies ----------

    private func suggest() {        // the button in the bar while listening
        guard state == .pending || state == .talking else { return }
        holdTimer?.invalidate(); _ = rec.stop(); state = .working
        let mine = job; dropLive(true)
        Task { await erasing?.value; if let at = await starting?.value, mine == job { runSuggest(at, nil) } }
    }

    private func runSuggest(_ at: Begin, _ avoid: String?) {
        guard let pic = at.picture else { say("I can't see this window. Allow Screen Recording for Dictator in Settings.", "Settings"); return }
        run { [self] in
            working("Reading the conversation")
            let mine = job, tone = Settings.defaultTone, text = try await Gemini.reply(tone, pic, avoid)
            if mine != job { return }
            if text.isEmpty { say("I don't see a message to answer. Select it, then press your button.", nil); return }
            try await putNew(at, text, tone, pic, suggested: true)
        }
    }

    // Works out a reply to the text you selected. It never goes over that text:
    // it waits in the bar until you click the box where it should go.
    private var waitingReply = "", waitingFor: String?, waitingTone = Tone(name: "", how: ""), placing = false

    private func answerSelected(_ message: String, _ avoid: String?) {
        newJob()
        run { [self] in
            working("Thinking of a reply")
            let mine = job, text = try await Gemini.replyTo(message, Settings.defaultTone, avoid)
            if mine != job { return }
            if text.isEmpty { say("I could not think of a reply to that. Try selecting more of it.", nil); return }
            waitingFor = message; waitingTone = Settings.defaultTone
            holdUp(text, Chip("Another idea") { [unowned self] in answerSelected(message, text) })
        }
    }

    // Shows finished text in the bar until you click where it should go.
    private func holdUp(_ text: String, _ extra: Chip?) {
        waitingReply = text; lastText = text; Input.copy(text); state = .placing
        let shown = text.count > 420 ? text.prefix(400).trimmingCharacters(in: .whitespacesAndNewlines) + "..." : text
        bar.display(shown + "\n\nClick the box where you want it, or paste it with Command + V.", (extra.map { [$0] } ?? []) + [closer])
    }

    private func placeReply() {
        if placing { return }
        placing = true; let mine = job
        Task {
            defer { placing = false }
            await pause(200)            // let the click land
            if mine != job || state != .placing { return }
            if !(await Focus.canType(false)) { return }         // not a text box: keep waiting
            let at = Begin(); at.mouse = Focus.mouse; at.place = await Focus.front(); at.at = await Focus.find()
            if mine != job || state != .placing { return }
            state = .working
            run { [self] in try await putNew(at, waitingReply, waitingTone, nil, suggested: waitingFor != nil); session?.replyTo = waitingFor }
        }
    }

    private func suggestAgain() {
        guard state == .tones, let s = session else { return }
        newJob()
        run { [self] in
            working("Thinking of a reply")
            let mine = job, tone = Settings.defaultTone, text: String
            if let m = s.replyTo { text = try await Gemini.replyTo(m, tone, s.current) } else if let p = s.picture { text = try await Gemini.reply(tone, p, s.current) } else { return }
            if mine != job { return }
            if text.isEmpty { say("I don't see a message to answer. Select it, then press your button.", nil); return }
            if !s.suggested { try await swap(s, text, suggestName, mine); return }      // your own words stay under As I said it
            try await swap(s, text, tone.name, mine)
            if s.current == text { s.original = text; s.baseTone = tone.name; s.versions = [:] }
        }
    }

    // ---------- reading aloud ----------

    private var reader: Reader?, summary = false, readEnded = false, readText = ""

    private func stopReading() { let r = reader; reader = nil; readEnded = false; bar.still = false; if let r { DispatchQueue.global().async { r.stop() } } }

    private func readAloud(_ text: String, _ shorter: Bool) {
        newJob()
        run { [self] in
            var text = text; let mine = job
            if shorter {
                working("Making a summary"); text = try await Gemini.summarize(String(text.prefix(60000)))
                if mine != job { return }
                if text.isEmpty { say("I could not make a summary of that.", nil); return }
                lastText = text
            }
            beginReading(text, shorter)
        }
    }
    private func beginReading(_ text: String, _ shorter: Bool) {
        stopReading(); summary = shorter; readText = text; session = nil; again = nil
        let r = Reader(text, Settings.data.voice); reader = r
        if r.words.isEmpty { close(); return }
        state = .reading; showReading(); r.start()
    }
    private func showReading() {
        guard let r = reader else { return }
        var c: [Chip] = []
        if readEnded { c.append(Chip("Read again") { [unowned self] in beginReading(readText, summary) }) }
        else { c.append(Chip(r.paused ? "Play" : "Pause", strong: true) { [unowned self] in if let r = reader { r.hold(!r.paused); showReading() } }) }
        if summary { c.append(Chip("Copy") { [unowned self] in Input.copy(readText) }) }
        c.append(closer)
        if summary { bar.showPanel(r.words, c); bar.still = readEnded } else { bar.listen("", c); bar.follows(true) }
    }
    private func readFrame() {
        guard let r = reader, !readEnded else { return }
        if let why = r.trouble { stopReading(); say(why, nil); return }
        if !summary {
            let p = r.pieces[r.now()]
            if p.sound == nil { bar.readLine(p.text, 0) } else {
                let at = max(0, r.at - Double(p.a)), w = p.text.components(separatedBy: " "), i = min(Int(at), w.count)
                var n = w.prefix(i).reduce(0) { $0 + $1.count + 1 }
                if i < w.count { n += Int(((at - Double(i)) * Double(w[i].count)).rounded()) }
                bar.readLine(p.text, n)
            }
        }
        if !r.done { return }
        if summary { readEnded = true; showReading() } else { close() }         // the summary stays until you close it
    }

    // ---------- messages ----------

    private func say(_ text: String, _ button: String?) {
        state = .message
        var c: [Chip] = []
        if button == "Settings" { c.append(Chip("Open settings", strong: true) { [unowned self] in close(); openSettings() }) }
        if button == "Try again" { c.append(Chip("Try again", strong: true) { [unowned self] in if let w = again { newJob(); state = .working; run(w) } }) }
        c.append(closer); bar.display(text, c)
        hideTimer?.invalidate()
        if button == nil { hideTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in MainActor.assumeIsolated { if self?.state == .message { self?.close() } } } }
    }
}

// On a test Mac nobody can watch the screen, so the test asks the app what it shows. Off for everyone else.
@MainActor enum SelfTest {
    static func start(_ app: App) {
        guard let dir = Settings.test("DICTATOR_TEST_FOLDER") else { return }
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in MainActor.assumeIsolated {
            var s = "\(app.state) | " + app.bar.about
            for n in ["Friendly", "Professional", "Read it", "Read a summary", "Suggest reply", "Pause", "Play", "Done", "As I said it", "As it was", "Another idea", "Open settings", "x"] { if let p = app.bar.spot(n) { s += "\n\(n)=\(Int(p.x)),\(Int(p.y))" } }
            s += "\ntrusted=\(AXIsProcessTrusted())"
            try? s.write(toFile: dir + "/shows.txt", atomically: true, encoding: .utf8)
        } }
    }
}
