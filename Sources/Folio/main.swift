import AppKit

#if DEBUG
MainActor.assumeIsolated { if WindowChecks.wanted { WindowChecks.run() } }
#endif
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
