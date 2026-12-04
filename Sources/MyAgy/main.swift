import AppKit
import Foundation

if CommandLine.arguments.contains("--self-test") {
    exit(SelfTestRunner.run())
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
