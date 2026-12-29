import AppKit
import Foundation

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        CommandLine.arguments.contains("--refuse-quit") ? .terminateCancel : .terminateNow
    }
}

// Every fixture exits by itself, even if the parent verifier is interrupted.
if CommandLine.arguments.contains("--worker") {
    let until = ContinuousClock.now + .seconds(30)
    var value: UInt64 = 1
    while ContinuousClock.now < until { value = value &* 1664525 &+ 1013904223 }
    print(value)
} else if CommandLine.arguments.contains("--agent") {
    Thread.sleep(forTimeInterval: 90)
} else {
    let app = NSApplication.shared
    let delegate = Delegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    DispatchQueue.main.asyncAfter(deadline: .now() + 30) { exit(0) }
    app.run()
    withExtendedLifetime(delegate) {}
}
