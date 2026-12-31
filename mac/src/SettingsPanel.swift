import AVFoundation
import SwiftUI

@MainActor final class SettingsModel: ObservableObject {
    unowned let app: App
    @Published var d = Settings.data
    @Published var code = ""
    @Published var key = ""
    @Published var told = ""
    @Published var toldGood = false
    @Published var checking = false
    @Published var start = false
    @Published var version = "You have version " + Updater.short
    @Published var updating = false
    @Published var grabbing = 0
    @Published var keyNote = ""
    @Published var canType = false
    @Published var canHear = false
    @Published var canSee = false
    let voices = [("Warm", "Sulafat"), ("Friendly", "Achird"), ("Clear", "Iapetus"), ("Soft", "Achernar"), ("Deep", "Algenib"), ("Mac voice (no internet needed)", "Mac")]
    let models = ["", "gemini-3.8-flash", "gemini-3.6-flash", "gemini-3.5-flash-lite"]
    var mics: [AVCaptureDevice] = Recorder.microphones()
    init(_ a: App) { app = a; load() }

    func load() { d = Settings.data; if d.mode.isEmpty { d.mode = "shared" }; code = Settings.code; key = Settings.apiKey; start = Settings.startsWithMac; refresh() }
    func refresh() { canType = AXIsProcessTrusted(); canHear = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized; canSee = CGPreflightScreenCaptureAccess() }

    func allowType() { _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary); pane("Privacy_Accessibility") }
    func allowHear() { if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { self.refresh(); self.mics = Recorder.microphones() } } } else { pane("Privacy_Microphone") } }
    func allowSee() { if !CGRequestScreenCaptureAccess() { pane("Privacy_ScreenCapture") } }
    private func pane(_ p: String) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?" + p)!) }

    func check() {
        checking = true; told = "Checking..."; toldGood = true; let sh = d.mode != "own", k = (sh ? code : key).trimmed, old = Settings.data.model
        Task {
            Settings.data.model = sh ? old : d.model
            do { try await Gemini.check(k, sh); told = "It works."; toldGood = true } catch { told = (error as? GeminiError)?.message ?? "That did not work."; toldGood = false }
            Settings.data.model = old; checking = false
        }
    }
    func checkUpdate() { if updating { return }; updating = true; version = "Checking..."; app.updateChecked(); Task { let r = await Updater.check(true); version = Updater.waiting ? "A new version is ready. It goes in when you close this window." : r; updating = false } }

    func grab(_ n: Int) {
        if !canType { keyNote = "Allow Dictator to type first, at the top."; return }
        grabbing = n; keyNote = ""
        app.hooks.grab { h in DispatchQueue.main.async {
            self.grabbing = 0
            if let h, h.tooEasy { self.keyNote = "You type with that key. Add Control, Option or Command to it, or pick another one."; return }
            if n == 1 { if let h { self.d.button1 = h.text } } else { self.d.button2 = h?.text ?? "" }
        } }
    }
    func name(_ n: Int) -> String { grabbing == n ? "Press it now...  (Esc to clear)" : Hotkey.parse(n == 1 ? d.button1 : d.button2)?.display ?? (n == 1 ? "Click to choose" : "Second button (optional)") }

    func save() -> Bool {
        Settings.code = code.trimmed; Settings.apiKey = key.trimmed
        if d.button2 == d.button1 { d.button2 = "" }
        let t = Settings.parseTones(d.tones); if t.isEmpty { d.tones = Settings.defaultTones }
        if !Settings.tones.isEmpty, !Settings.parseTones(d.tones).contains(where: { $0.name == d.defaultTone }) { d.defaultTone = Settings.parseTones(d.tones)[0].name }
        d.skipVersion = Settings.data.skipVersion; Settings.data = d
        do { try Settings.save() } catch { told = "Could not save: " + error.localizedDescription; toldGood = false; return false }
        Settings.startsWithMac = start
        app.useKeys(); return true
    }
}

@MainActor final class SettingsPanel: NSObject, NSWindowDelegate {
    let model: SettingsModel, window: NSWindow; private let closed: () -> Void; private var timer: Timer?
    init(_ app: App, _ f: @escaping () -> Void) {
        model = SettingsModel(app); closed = f
        let h = min(760, (NSScreen.main?.visibleFrame.height ?? 800) - 60)
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: h), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Dictator"; window.isReleasedWhenClosed = false; window.delegate = self; window.contentMinSize = CGSize(width: 520, height: 420)
        window.contentView = NSHostingView(rootView: SettingsView(m: model) { [weak self] in if self?.model.save() == true { self?.window.close() } })
        window.center()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.model.refresh() } }
    }
    func windowWillClose(_ n: Notification) { timer?.invalidate(); model.app.hooks.grab(nil); closed() }
}

struct SettingsView: View {
    @ObservedObject var m: SettingsModel; let done: () -> Void
    private func note(_ s: String) -> some View { Text(s).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    @ViewBuilder private func allow(_ what: String, _ why: String, _ ok: Bool, _ f: @escaping () -> Void) -> some View {
        HStack(alignment: .top) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill").foregroundStyle(ok ? .green : .orange).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) { Text(what); note(why) }
            Spacer(); if ok { Text("Allowed").foregroundStyle(.secondary) } else { Button("Allow", action: f) }
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("1. Let Dictator work on this Mac") {
                    allow("Type into your boxes and hear your button", "Turn on Dictator in the list that opens. If it is already on, turn it off and on again.", m.canType, m.allowType)
                    allow("Use the microphone", "Only while you are dictating.", m.canHear, m.allowHear)
                    if m.d.lookAtConversation { allow("See the window you are writing in", "The Mac calls this Screen Recording. Open Dictator again afterwards.", m.canSee, m.allowSee) }
                }
                Section("2. Connection") {
                    Picker("Key", selection: $m.d.mode) { Text("Use the Dream Builds key").tag("shared"); Text("Use my own Gemini key").tag("own") }.pickerStyle(.radioGroup)
                    HStack { SecureField(m.d.mode == "own" ? "Gemini key" : "Access code", text: m.d.mode == "own" ? $m.key : $m.code); Button("Check", action: m.check).disabled(m.checking) }
                    if !m.told.isEmpty { Text(m.told).foregroundStyle(m.toldGood ? Color.primary : Color.red) }
                    if m.d.mode == "own" {
                        Link("Get a key from Google", destination: URL(string: "https://aistudio.google.com/apikey")!)
                        note("Your key is kept in this Mac's Keychain. On Google's free plan, Google may use what you send to improve its products.")
                        Picker("Model for rewriting", selection: $m.d.model) { ForEach(m.models + (m.models.contains(m.d.model) ? [] : [m.d.model]), id: \.self) { Text($0.isEmpty ? "Automatic" : $0).tag($0) } }
                    } else { note("Type the access code you were given. You only do this once on each computer.") }
                }
                Section("3. Your dictate button") {
                    note("Click a box, then press the key, key combination or mouse button you want. For F1 to F12, hold fn as well.")
                    HStack { Button { m.grab(1) } label: { Text(m.name(1)).frame(maxWidth: .infinity) }; Button { m.grab(2) } label: { Text(m.name(2)).frame(maxWidth: .infinity) } }.controlSize(.large)
                    if !m.keyNote.isEmpty { Text(m.keyNote).foregroundStyle(.red) }
                    note("Press once to talk, press again to stop.\nHold it, explain what you want to say, and let go: it writes the message for you.\nSelect any text first, then press once: change its tone, get a reply, or have it read to you.\nPress twice quickly: it suggests a reply (needs the option below).")
                }
                Section("4. How it writes") {
                    Picker("Tone when it writes for me", selection: $m.d.defaultTone) { ForEach(Settings.parseTones(m.d.tones), id: \.name) { Text($0.name).tag($0.name) } }
                    Picker("Speed", selection: $m.d.speed) { Text("Best writing").tag("best"); Text("Fastest").tag("fast") }
                    Picker("Microphone", selection: $m.d.microphone) { Text("Mac default").tag(""); ForEach(m.mics, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) } }
                    Picker("Voice that reads to you", selection: $m.d.voice) { ForEach(m.voices, id: \.1) { Text($0.0).tag($0.1) } }
                    VStack(alignment: .leading) { Text("Names and words to spell right"); TextEditor(text: $m.d.words).font(.body).frame(height: 48) }
                }
                Section("5. Options") {
                    VStack(alignment: .leading) { Toggle("Look at my conversation, so it can suggest replies", isOn: $m.d.lookAtConversation); note("Sends Google a picture of the window you are typing in, only when you ask for a reply or hold the button to explain.") }
                    VStack(alignment: .leading) { Toggle("Type the words into my box while I talk", isOn: $m.d.typeLive); note("Turn this off if an app gets the letters wrong. The text then goes in when you stop.") }
                    Toggle("Click into the box my mouse is over when I start", isOn: $m.d.clickIntoBox)
                    Toggle("Play a soft sound when it starts and stops", isOn: $m.d.sounds)
                    Toggle("Start with the Mac", isOn: $m.start)
                    Toggle("Update by itself, while I am not dictating", isOn: $m.d.autoUpdate)
                }
                Section("6. Tones") {
                    note("One on each line: the name, then = and how it should sound. Add your own.")
                    TextEditor(text: $m.d.tones).font(.body).frame(height: 150)
                }
            }.formStyle(.grouped)
            Divider()
            HStack { Button("Check for updates", action: m.checkUpdate).disabled(m.updating); note(m.version).lineLimit(3); Spacer(); Button("Save", action: done).keyboardShortcut(.defaultAction) }.padding(14)
        }
    }
}
