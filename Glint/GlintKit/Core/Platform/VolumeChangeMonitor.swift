// GlintCore platform · VolumeChangeMonitor: NSWorkspace mount / unmount notifications as an AsyncStream, for
// VolumeService(changes: VolumeChangeMonitor.stream). Each stream has its own observers, removed when the consumer
// stops iterating (cancellation or deinit) — nothing outlives the stream.
import AppKit
import Foundation

public enum VolumeChangeMonitor {
    /// NSWorkspace.shared.notificationCenter.
    public static func stream() -> AsyncStream<VolumeChange> {
        stream(notificationCenter: NSWorkspace.shared.notificationCenter)
    }

    /// The same over any center (tests post their own notifications).
    public static func stream(notificationCenter center: NotificationCenter) -> AsyncStream<VolumeChange> {
        AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let observers = Observers(center: center)
            observers.add(center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: nil) { note in
                if let url = volumeURL(in: note.userInfo) { continuation.yield(.mounted(url)) }
            })
            observers.add(center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: nil) { note in
                if let url = volumeURL(in: note.userInfo) { continuation.yield(.unmounted(url)) }
            })
            continuation.onTermination = { _ in observers.removeAll() }
        }
    }

    /// NSWorkspace.volumeURLUserInfoKey, falling back to the legacy "NSDevicePath" string.
    static func volumeURL(in userInfo: [AnyHashable: Any]?) -> URL? {
        if let url = userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL { return url }
        if let path = userInfo?["NSDevicePath"] as? String, path.hasPrefix("/") {
            return URL(filePath: path, directoryHint: .isDirectory)
        }
        return nil
    }

    /// Observer tokens of one stream, removed exactly once. NSObjectProtocol tokens are not Sendable, so the box is
    /// @unchecked Sendable and every access goes through the lock.
    private final class Observers: @unchecked Sendable {
        private let center: NotificationCenter
        private let lock = NSLock()
        private var tokens: [any NSObjectProtocol]? = []

        init(center: NotificationCenter) { self.center = center }

        func add(_ token: any NSObjectProtocol) {
            let ended = lock.withLock { () -> Bool in
                guard tokens != nil else { return true }
                tokens?.append(token)
                return false
            }
            if ended { center.removeObserver(token) }   // the stream already terminated
        }

        func removeAll() {
            let list = lock.withLock { () -> [any NSObjectProtocol] in
                defer { tokens = nil }
                return tokens ?? []
            }
            for token in list { center.removeObserver(token) }
        }
    }
}
