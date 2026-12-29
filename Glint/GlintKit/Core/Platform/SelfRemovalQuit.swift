// GlintCore platform · SelfRemovalQuit: the live collaborators at the end of Glint 제거, the quit and the preference
// clearing, each guarded so a test process can never terminate itself or clear its preferences.
//
// The quit raises a process-local flag first (memory only: a UserDefaults write would recreate the preferences file the
// run just moved), then makes every window non-restorable, then terminates. The app delegate reads the flag at
// applicationShouldTerminate and turns restoration off again for any window that appeared since, so AppKit has no
// restorable window to write "Saved Application State/<bundle id>.savedState" for on the way out.
import AppKit
import Foundation
import Synchronization

/// Glint is quitting because it removed itself. Process-local, never persisted; set once, never cleared.
public final class RemovalQuitFlag: Sendable {
    public static let shared = RemovalQuitFlag()
    private let value = Mutex(false)

    public init() {}

    public var isSet: Bool { value.withLock { $0 } }

    public func set() { value.withLock { $0 = true } }
}

public struct SelfRemovalQuit: Sendable {
    let isTestProcess: Bool
    let flag: RemovalQuitFlag
    let disableRestoration: @MainActor @Sendable () -> Void
    let terminate: @MainActor @Sendable () -> Void

    init(isTestProcess: Bool, flag: RemovalQuitFlag, disableRestoration: @escaping @MainActor @Sendable () -> Void,
         terminate: @escaping @MainActor @Sendable () -> Void) {
        self.isTestProcess = isTestProcess
        self.flag = flag
        self.disableRestoration = disableRestoration
        self.terminate = terminate
    }

    /// The app's quit: the shared flag, NSApp's windows, NSApplication.terminate.
    public static let live = SelfRemovalQuit(isTestProcess: EngineEnvironment.isRunningTests, flag: .shared,
                                             disableRestoration: { disableWindowRestoration() },
                                             terminate: { NSApplication.shared.terminate(nil) })

    /// Flag, restoration off, terminate, in that order, on the main actor. Answers whether it quit (never in a test
    /// process).
    @discardableResult
    public func callAsFunction() async -> Bool {
        guard !isTestProcess else {
            Log.app.notice("self removal: quit skipped in a test process")
            return false
        }
        await MainActor.run {
            flag.set()
            disableRestoration()
            terminate()
        }
        return true
    }

    /// Before the run moves "Saved Application State/<bundle id>.savedState": restoration goes off now, because AppKit
    /// writes that state lazily while the app runs (a window that moves or resizes), not only at quit, and would put
    /// the folder back. The flag stays clear and nothing terminates: the run may still fail and leave Glint open.
    /// Never in a test process.
    public func prepare() async {
        guard !isTestProcess else { return }
        await MainActor.run { disableRestoration() }
    }

    /// Every window of the app stops being restorable and its restorable state is dropped: AppKit then has nothing
    /// to encode into the saved application state. Called before the saved state moves, by the quit, and again by
    /// the app delegate.
    @MainActor public static func disableWindowRestoration() {
        for window in NSApplication.shared.windows {
            window.isRestorable = false
            window.disableSnapshotRestoration()
        }
    }
}

/// Clears Glint's own preferences domain (self removal, after its plist went to the Trash). Never in a test process.
public struct PreferencesDomainClearing: Sendable {
    let isTestProcess: Bool
    let clear: @Sendable () -> Void

    init(isTestProcess: Bool, clear: @escaping @Sendable () -> Void) {
        self.isTestProcess = isTestProcess
        self.clear = clear
    }

    public static let live = PreferencesDomainClearing(isTestProcess: EngineEnvironment.isRunningTests) {
        UserDefaults.standard.removePersistentDomain(forName: AppPaths.bundleID)
    }

    /// Answers whether it cleared the domain.
    @discardableResult
    public func callAsFunction() async -> Bool {
        guard !isTestProcess else {
            Log.app.notice("self removal: preferences left alone in a test process")
            return false
        }
        clear()
        return true
    }
}
