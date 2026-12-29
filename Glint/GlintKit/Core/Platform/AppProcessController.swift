// GlintCore platform · AppProcessController: the live AppProcessControlling over NSWorkspace and libproc.
// Quit = NSRunningApplication.terminate() then polling isTerminated until the timeout; helpers inside the bundle
// are found by executable path prefix and ended with SIGTERM, same uid only.
import AppKit
import Darwin
import Foundation

public struct AppProcessController: AppProcessControlling {
    private let pollInterval: Duration

    public init(pollInterval: Duration = .milliseconds(100)) {
        self.pollInterval = pollInterval
    }

    public func runningApps() async -> [RunningAppInfo] {
        await MainActor.run {
            NSWorkspace.shared.runningApplications.compactMap { app in
                app.isTerminated ? nil : RunningAppInfo(pid: app.processIdentifier, bundleID: app.bundleIdentifier,
                                                        localizedName: app.localizedName, bundleURL: app.bundleURL,
                                                        executableName: app.executableURL?.lastPathComponent)
            }
        }
    }

    public func processes(inside bundle: URL) async -> [RunningProcess] {
        let prefix = EngineEnvironment.normalized(bundle.resolvingSymlinksInPath().path(percentEncoded: false)) + "/"
        return RunningAppsService.currentProcesses().compactMap { process in
            guard let path = process.path, EngineEnvironment.normalized(path).hasPrefix(prefix) else { return nil }
            return RunningProcess(pid: process.pid, executablePath: path, uid: Self.uid(of: process.pid) ?? UInt32.max)
        }
    }

    public func quit(bundle: URL, timeout: Duration) async -> QuitOutcome {
        await terminate(bundle: bundle, force: false, timeout: timeout)
    }

    public func forceQuit(bundle: URL) async -> QuitOutcome {
        await terminate(bundle: bundle, force: true, timeout: .seconds(3))
    }

    public func terminateHelpers(_ pids: [Int32]) async {
        let me = getuid()
        for pid in pids where pid > 1 && pid != getpid() && Self.uid(of: pid) == me {
            kill(pid, SIGTERM)
        }
    }

    // MARK: Pieces

    private func terminate(bundle: URL, force: Bool, timeout: Duration) async -> QuitOutcome {
        let target = EngineEnvironment.normalized(bundle.resolvingSymlinksInPath().path(percentEncoded: false))
        let apps = await MainActor.run {
            NSWorkspace.shared.runningApplications.filter { app in
                guard !app.isTerminated, let url = app.bundleURL else { return false }
                return EngineEnvironment.normalized(url.resolvingSymlinksInPath().path(percentEncoded: false)) == target
            }
        }
        guard !apps.isEmpty else { return .notRunning }
        var refused = false
        for app in apps {
            let accepted = await MainActor.run { force ? app.forceTerminate() : app.terminate() }
            if !accepted { refused = true }
        }
        if refused && !force { return .refused }
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            let gone = await MainActor.run { apps.allSatisfy(\.isTerminated) }
            if gone { return .quit }
            try? await Task.sleep(for: pollInterval)
        }
        let gone = await MainActor.run { apps.allSatisfy(\.isTerminated) }
        return gone ? .quit : .timedOut
    }

    /// The real uid of a process (proc_pidinfo PROC_PIDTBSDINFO), nil when it cannot be read.
    static func uid(of pid: pid_t) -> UInt32? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_uid
    }
}
