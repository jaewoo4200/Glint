// GlintFeatures · PerformanceProcessRules: the pure rules behind 성능 › 무거운 프로세스 (research/DECISIONS.md D7-3a).
// Which rows a scan shows, which of them may be checked, and how a set of checked rows becomes a plan once a fresh
// scan says which of them are still running. No services here: the store feeds the scans in and runs what comes out.
import Foundation
import GlintCore

enum PerformanceProcessRules {
    /// A row is shown at or above either threshold: 0.25 busy cores (Activity Monitor's "% CPU" 25) or 1 GB of
    /// memory. Decimal GB, the unit every Glint screen writes (ByteCountText), so the panel's "1 GB 이상" and its rows
    /// agree: a 1.06 GB process reads "1.1 GB" and is listed.
    static let minimumCPU: Double = 0.25
    static let minimumMemory: ByteCount = 1_000_000_000
    /// One scan = two readings this far apart (the live monitor reuses a recent reading, the fake never waits).
    static let scanInterval: Duration = .seconds(2)
    /// How long a polite quit may take before the run reports the app as not responding.
    static let quitTimeout: Duration = .seconds(10)

    /// The rows worth showing, busiest first (the scan's order), protected ones included (they are shown, never
    /// actionable).
    static func heavy(_ scan: ProcessScan, minimumCPU: Double = minimumCPU,
                      minimumMemory: ByteCount = minimumMemory) -> [ProcessLoad] {
        scan.heavy(minimumCPU: minimumCPU, minimumMemory: minimumMemory)
    }

    /// Only unprotected rows can be checked (a root or other user's process, an Apple system program, Glint itself
    /// never can).
    static func canSelect(_ process: ProcessLoad) -> Bool { process.isActionable }

    /// The same process in a later scan: same pid and the same program (a reused pid is a different process).
    static func isSameProcess(_ a: ProcessLoad, _ b: ProcessLoad) -> Bool {
        a.pid == b.pid && a.name == b.name && a.bundleID == b.bundleID && a.executablePath == b.executablePath
    }

    /// `chosen` against a fresh scan: rows no longer running (or whose pid now belongs to another program) are
    /// refused, protected rows are refused, the rest split into apps (quit through their bundle, one step per bundle)
    /// and helpers (SIGTERM by pid).
    static func plan(chosen: [ProcessLoad], current: ProcessScan) -> PerformanceStore.ProcessPlan {
        var plan = PerformanceStore.ProcessPlan()
        var bundles: Set<String> = []
        for process in chosen {
            guard canSelect(process), current.processes.contains(where: { isSameProcess($0, process) }) else {
                plan.refused.append(process)
                continue
            }
            if let bundle = process.bundleURL {
                // Two rows of one bundle are one quit (quit(bundle:) ends every instance of it).
                guard bundles.insert(bundle.standardizedFileURL.path(percentEncoded: false)).inserted else { continue }
                plan.apps.append(process)
            } else {
                plan.helpers.append(process)
            }
        }
        return plan
    }

    /// What a polite quit's outcome means for the report: a quit that timed out becomes a force quit only when the
    /// sheet's "강제 종료" box was on (`forced` is then the force quit's outcome, else nil).
    static func outcome(quit: QuitOutcome, forced: QuitOutcome?) -> PerformanceStore.ProcessOutcome {
        switch quit {
        case .quit: return .quit
        case .notRunning: return .vanished
        case .refused: return .refused
        case .timedOut:
            switch forced {
            case .quit?, .notRunning?: return .forceQuit
            default: return .timedOut
            }
        }
    }

    /// "142 %": busy cores × 100, as Activity Monitor's % CPU column writes it.
    static func cpuText(_ cores: Double) -> String { "\(Int((max(cores, 0) * 100).rounded()).formatted()) %" }
}
