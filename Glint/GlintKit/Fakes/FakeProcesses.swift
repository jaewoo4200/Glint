// GlintFakes · FakeProcessMonitor: the "무거운 프로세스" list of the sample Mac.
//
// Public API:
//   FakeProcessMonitor(world:timing:)   ProcessMonitoring. `scan(interval:)` waits one FakeTiming pause (never the
//                                       real interval), moves the clock by `interval`, and returns the world's
//                                       `processes` busiest first. The running sample apps (FakeWorld.runningApps)
//                                       are in the list with a bundle; `world.quit(bundleID:)` removes one, so a quit
//                                       through FakeAppProcessControl disappears from the next scan.
//   ProcessLoad.sampleProcesses(uid:)   the fixed rows behind the fake (one of them Glint itself, one a root daemon).
import Foundation
import GlintCore

public struct FakeProcessMonitor: ProcessMonitoring {
    let world: FakeWorld
    let timing: FakeTiming

    public init(world: FakeWorld, timing: FakeTiming = .instant) {
        self.world = world
        self.timing = timing
    }

    public func scan(interval: Duration) async -> ProcessScan {
        try? await timing.pause(1)
        world.advance(by: interval)
        let running = Set(world.runningApps.map { $0.bundleID.lowercased() })
        let rows = world.processes.filter { row in
            guard let id = row.bundleID else { return true }
            return running.contains(id.lowercased())
        }
        return ProcessScan(processes: ProcessRules.sorted(rows), interval: interval, coreCount: 10, sampledAt: world.now)
    }
}

extension ProcessLoad {
    /// The sample Mac's processes: two busy apps, a build job, a few helpers, Glint itself and one root daemon.
    public static func sampleProcesses(uid: UInt32, home: String) -> [ProcessLoad] {
        let apps = home + "/Applications"
        return [
            ProcessLoad(pid: 4123, name: "Google Chrome", bundleID: "com.google.Chrome",
                        bundleURL: URL(filePath: "/Applications/Google Chrome.app"),
                        executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                        cpuCores: 1.42, memoryBytes: 2_950_000_000, ownerUID: uid),
            ProcessLoad(pid: 4188, name: "Google Chrome Helper (Renderer)", bundleID: "com.google.Chrome.helper.renderer",
                        bundleURL: nil,
                        executablePath: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)",
                        cpuCores: 0.61, memoryBytes: 1_310_000_000, ownerUID: uid),
            ProcessLoad(pid: 5020, name: "Xcode", bundleID: "com.apple.dt.Xcode",
                        bundleURL: URL(filePath: "/Applications/Xcode.app"),
                        executablePath: "/Applications/Xcode.app/Contents/MacOS/Xcode",
                        cpuCores: 0.38, memoryBytes: 3_420_000_000, ownerUID: uid),
            ProcessLoad(pid: 5101, name: "swift-frontend", bundleID: nil, bundleURL: nil,
                        executablePath: "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift-frontend",
                        cpuCores: 3.80, memoryBytes: 1_820_000_000, ownerUID: uid),
            ProcessLoad(pid: 611, name: "Dropbox", bundleID: "com.getdropbox.dropbox",
                        bundleURL: URL(filePath: apps + "/Dropbox.app"),
                        executablePath: apps + "/Dropbox.app/Contents/MacOS/Dropbox",
                        cpuCores: 0.04, memoryBytes: 410_000_000, ownerUID: uid),
            ProcessLoad(pid: 702, name: "Slack", bundleID: "com.tinyspeck.slackmacgap",
                        bundleURL: URL(filePath: "/Applications/Slack.app"),
                        executablePath: "/Applications/Slack.app/Contents/MacOS/Slack",
                        cpuCores: 0.11, memoryBytes: 1_060_000_000, ownerUID: uid),
            ProcessLoad(pid: 3990, name: "node", bundleID: nil, bundleURL: nil,
                        executablePath: "/opt/homebrew/bin/node",
                        cpuCores: 0.92, memoryBytes: 740_000_000, ownerUID: uid),
            ProcessLoad(pid: 8877, name: "Glint", bundleID: AppPaths.bundleID,
                        bundleURL: URL(filePath: apps + "/Glint.app"),
                        executablePath: apps + "/Glint.app/Contents/MacOS/Glint",
                        cpuCores: 0.02, memoryBytes: 180_000_000, ownerUID: uid, protection: .glint),
            ProcessLoad(pid: 1, name: "launchd", bundleID: nil, bundleURL: nil, executablePath: "/sbin/launchd",
                        cpuCores: 0.01, memoryBytes: 24_000_000, ownerUID: 0, protection: .system),
            ProcessLoad(pid: 312, name: "WindowServer", bundleID: nil, bundleURL: nil,
                        executablePath: "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/Resources/WindowServer",
                        cpuCores: 0.47, memoryBytes: 1_120_000_000, ownerUID: 88, protection: .system),
        ]
    }
}
