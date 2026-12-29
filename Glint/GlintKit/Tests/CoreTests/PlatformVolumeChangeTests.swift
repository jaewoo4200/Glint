import AppKit
import Foundation
import GlintCore
import Testing

@Suite struct PlatformVolumeChangeTests {
    @Test func mountAndUnmountNotificationsBecomeChanges() async {
        let center = NotificationCenter()
        let stream = VolumeChangeMonitor.stream(notificationCenter: center)
        let volume = URL(filePath: "/Volumes/GlintTest", directoryHint: .isDirectory)
        center.post(name: NSWorkspace.didMountNotification, object: nil,
                    userInfo: [NSWorkspace.volumeURLUserInfoKey: volume])
        center.post(name: NSWorkspace.didMountNotification, object: nil, userInfo: [:])   // no URL: ignored
        center.post(name: NSWorkspace.didUnmountNotification, object: nil, userInfo: ["NSDevicePath": "/Volumes/Legacy"])
        center.post(name: NSWorkspace.didUnmountNotification, object: nil,
                    userInfo: [NSWorkspace.volumeURLUserInfoKey: volume])
        var received: [VolumeChange] = []
        for await change in stream {
            received.append(change)
            if received.count == 3 { break }
        }
        #expect(received == [.mounted(volume),
                             .unmounted(URL(filePath: "/Volumes/Legacy", directoryHint: .isDirectory)),
                             .unmounted(volume)])
        // The consumer stopped: posting again reaches no observer and must not crash.
        center.post(name: NSWorkspace.didMountNotification, object: nil,
                    userInfo: [NSWorkspace.volumeURLUserInfoKey: volume])
    }

    @Test func liveStreamCanBeCancelled() async {
        let task = Task {
            var count = 0
            for await _ in VolumeChangeMonitor.stream() { count += 1 }
            return count
        }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        _ = await task.value   // returns once cancellation terminated the stream (observers removed)
    }
}
