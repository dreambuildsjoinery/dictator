import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Settings.load()
    let args = CommandLine.arguments, others = NSRunningApplication.runningApplications(withBundleIdentifier: Settings.bundle).filter { $0.processIdentifier != getpid() && !$0.isTerminated }
    if !args.contains("--updated") && !args.contains("--back"), let o = others.first { o.activate(options: []); exit(0) }       // only one at a time
    if Updater.moveToApplications() { exit(0) }
    let me = App()
    app.delegate = me
    withExtendedLifetime(me) { app.run() }
}
