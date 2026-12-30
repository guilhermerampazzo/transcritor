import AppKit
let app = NSApplication.shared
let myPID = ProcessInfo.processInfo.processIdentifier
if NSRunningApplication.runningApplications(withBundleIdentifier: "com.guilherme.transcritor").contains(where: { $0.processIdentifier != myPID }) {
    exit(0) // já existe uma instância rodando: evita dois ícones e dois overlays
}
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
