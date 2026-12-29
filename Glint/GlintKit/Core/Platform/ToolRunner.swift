// GlintCore platform · ToolRunner: the live ToolRunning. simctl, launchctl, tmutil, brew, docker, dscacheutil through
// Foundation.Process with absolute paths and argument arrays (ProcessRunner), never a shell.
//
// Rules:
//   - `list` and `preview` only ever start read-only commands (listings, `--dry-run`, `launchctl print`).
//   - `run` re-lists right before a destructive command and drops every UDID / identifier / snapshot whose state
//     changed since it was last reviewed (`list` or `preview`); an item never reviewed must still match its listing's
//     criterion. Nothing left -> `Status.changedSinceReview`, nothing started.
//   - Bulk forms (`simctl delete unavailable|all`, `runtime delete all|--unusable`) cannot be expressed: every
//     identifier must be a UUID, every snapshot a date.
//   - Admin-only commands (pkgutil --forget, mdutil -E, the system launchd domain, the mDNSResponder HUP) are never
//     attempted: `Status.needsAdministrator` and "needs administrator".
//   - In a test process every destructive `run` is refused with -1 / "refused in test process" unless the runner was
//     built with `allowDestructiveInTests`.
import Darwin
import Foundation
import Synchronization

public struct ToolRunner: ToolRunning {
    public struct Timeouts: Sendable, Hashable {
        public var standard: Duration
        public var runtimeDelete: Duration

        public init(standard: Duration = .seconds(60), runtimeDelete: Duration = .seconds(600)) {
            self.standard = standard
            self.runtimeDelete = runtimeDelete
        }
    }

    /// Exit statuses ToolRunner reports itself. Tool statuses are passed through unchanged.
    public enum Status {
        public static let refusedInTestProcess: Int32 = -1
        public static let timedOut: Int32 = -2
        public static let launchFailed: Int32 = -3
        /// Every item named by the command changed (or vanished) since review: nothing was run.
        public static let changedSinceReview: Int32 = -4
        public static let invalidArguments: Int32 = -5
        public static let unparseableOutput: Int32 = -6
        /// EX_NOPERM (sysexits.h): the command needs root; v1 has no privileged helper.
        public static let needsAdministrator: Int32 = 77
        /// The tool is not installed (shell convention).
        public static let notInstalled: Int32 = 127
    }

    public enum Executables {
        public static let xcrun = "/usr/bin/xcrun"
        public static let launchctl = "/bin/launchctl"
        public static let pkgutil = "/usr/sbin/pkgutil"
        public static let tmutil = "/usr/bin/tmutil"
        public static let dscacheutil = "/usr/bin/dscacheutil"
        public static let mdutil = "/usr/bin/mdutil"
        public static let brewCandidates = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]

        public static func dockerCandidates(home: URL) -> [String] {
            ["/usr/local/bin/docker",
             home.appending(path: ".docker/bin/docker").path(percentEncoded: false),
             "/Applications/Docker.app/Contents/Resources/bin/docker",
             "/opt/homebrew/bin/docker"]
        }
    }

    /// stderrTail never exceeds this many UTF-8 bytes.
    public static let stderrTailLimit = 2048

    /// brew must not update itself, uninstall formulae (`cleanup` autoremoves unneeded dependencies by default) or
    /// phone home while we clean its cache.
    static let brewEnvironment = ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_AUTOREMOVE": "1",
                                  "HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_ENV_HINTS": "1",
                                  "HOMEBREW_NO_INSTALL_CLEANUP": "1", "HOMEBREW_NO_COLOR": "1"]

    public let home: URL
    public let allowDestructiveInTests: Bool
    public let timeouts: Timeouts
    private let isTestProcess: Bool
    private let ledger = ReviewLedger()
    /// The classic login-item list behind `.brokenLoginItems` and `.unregisterClassicLoginItem` (nil: no rows).
    let classic: (any ClassicLoginItemAccess)?
    let targetProbe: ClassicLoginItemTarget.Probe

    /// `home`: where ~/.docker/bin is looked up (EngineEnvironment.home in the app).
    /// `classic` / `targetProbe`: the classic login items and how their targets are looked up.
    public init(home: URL = URL.homeDirectory, allowDestructiveInTests: Bool = false, timeouts: Timeouts = Timeouts(),
                classic: (any ClassicLoginItemAccess)? = nil, targetProbe: ClassicLoginItemTarget.Probe = .live) {
        self.home = home
        self.allowDestructiveInTests = allowDestructiveInTests
        self.timeouts = timeouts
        self.classic = classic
        self.targetProbe = targetProbe
        isTestProcess = EngineEnvironment.isRunningTests
    }

    // MARK: Classification

    /// Everything except a runtime delete dry run changes the system.
    public static func isDestructive(_ command: ToolCommand) -> Bool {
        if case .simctlRuntimeDelete(_, dryRun: true) = command { return false }
        return true
    }

    /// Commands v1 never attempts because they need root.
    public static func needsAdministrator(_ command: ToolCommand) -> Bool {
        switch command {
        case .pkgutilForget, .reindexSpotlight: return true
        case .launchctlBootout(let domain, _), .launchctlBootstrap(let domain, _):
            if case .gui(let uid) = domain { return uid != getuid() }
            return true
        default: return false
        }
    }

    /// Why the command's arguments are refused before anything runs (nil: acceptable).
    public static func invalidArgument(in command: ToolCommand) -> String? {
        switch command {
        case .simctlDelete(let udids), .simctlPreviewsDelete(let udids):
            if udids.isEmpty { return "no simulator UDIDs given" }
            if let bad = udids.first(where: { UUID(uuidString: $0) == nil }) { return "not a simulator UDID: \(bad)" }
        case .simctlRuntimeDelete(let identifier, _):
            if UUID(uuidString: identifier) == nil { return "not a runtime image identifier: \(identifier)" }
        case .launchctlBootout(_, let label):
            if !isLaunchdLabel(label) { return "not a launchd label: \(label)" }
        case .launchctlBootstrap(_, let plistPath):
            if !plistPath.hasPrefix("/") || !plistPath.hasSuffix(".plist") || plistPath.contains("\0") {
                return "not an absolute .plist path: \(plistPath)"
            }
        case .pkgutilForget(let packageID):
            if packageID.isEmpty || packageID.hasPrefix("-") || packageID.contains(where: \.isWhitespace) {
                return "not a package identifier: \(packageID)"
            }
        case .tmutilDeleteLocalSnapshot(let date):
            if !ToolOutputParser.isSnapshotDate(date) { return "not a snapshot date (YYYY-MM-DD-HHMMSS): \(date)" }
        case .reindexSpotlight(let volumePath):
            if !volumePath.hasPrefix("/") { return "not an absolute volume path: \(volumePath)" }
        case .unregisterClassicLoginItem(_, let url):
            if let url, !url.isFileURL { return "not a file URL: \(url.absoluteString)" }
        case .dockerSystemPrune, .brewCleanup, .flushDNSCache:
            break
        }
        return nil
    }

    static func isLaunchdLabel(_ label: String) -> Bool {
        guard !label.isEmpty, label.utf8.count <= 512, !label.hasPrefix("-"), !label.hasPrefix(".") else { return false }
        return label.unicodeScalars.allSatisfy { s in
            (s.isASCII && (CharacterSet.alphanumerics.contains(s))) || "._-@+".unicodeScalars.contains(s)
        }
    }

    // MARK: ToolRunning · list

    public func list(_ listing: ToolListing) async throws(GlintError) -> [SimulatorDevice] {
        switch listing {
        case .unavailableSimulators:
            let devices = try await listDevices(.standard).map(\.device)
            let rows = Self.orphanedDevices(devices, knownRuntimes: try await knownRuntimeIdentifiers())
            ledger.record(rows.map { (DeviceSet.standard.key($0.id), Self.fingerprint($0)) })
            return rows
        case .previewSimulators:
            let rows = try await listDevices(.previews).map(\.device)
            ledger.record(rows.map { (DeviceSet.previews.key($0.id), Self.fingerprint($0)) })
            return rows
        case .unusableRuntimes:
            let rows = try await listRuntimes().filter { $0.isUnusable && $0.deletable }
            ledger.record(rows.map { (Self.runtimeKey($0.device.id), Self.fingerprint($0)) })
            return rows.map(\.device)
        case .localSnapshots:
            let dates = try await listSnapshotDates()
            ledger.record(dates.map { (Self.snapshotKey($0), "present") })
            return dates.map {
                SimulatorDevice(id: $0, name: "com.apple.TimeMachine.\($0).local", runtime: "/", state: "local",
                                isAvailable: true)
            }
        case .brokenLoginItems:
            return try brokenLoginItemRows()
        }
    }

    // MARK: ToolRunning · preview

    public func preview(_ command: ToolCommand) async throws(GlintError) -> ToolPreview {
        if let reason = Self.invalidArgument(in: command) {
            throw GlintError.toolFailed(command: Self.describe(command), status: Status.invalidArguments, stderr: reason)
        }
        switch command {
        case .simctlDelete(let udids):
            return try await previewDevices(udids, set: .standard, command: command)
        case .simctlPreviewsDelete(let udids):
            return try await previewDevices(udids, set: .previews, command: command)

        case .simctlRuntimeDelete(let identifier, _):
            let rows = try await listRuntimes()
            guard let row = rows.first(where: { $0.device.id == identifier }) else {
                return ToolPreview(command: command, affectedItems: [])
            }
            ledger.record([(Self.runtimeKey(identifier), Self.fingerprint(row))])
            let dry = await execute(Executables.xcrun, Self.runtimeDryRunArguments(identifier), timeout: timeouts.standard)
            var items = dry.stdoutText.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if items.isEmpty { items = ["\(row.device.name) \(identifier)"] }
            return ToolPreview(command: command, affectedItems: items, estimatedBytes: row.sizeBytes)

        case .launchctlBootout(let domain, let label):
            let target = domain.target(label: label)
            guard let path = await launchdJobPlistPath(domain: domain, label: label) else {
                return ToolPreview(command: command, affectedItems: [])
            }
            ledger.record([(Self.launchdKey(target), path)])
            return ToolPreview(command: command, affectedItems: [target, path])

        case .launchctlBootstrap(_, let plistPath):
            return ToolPreview(command: command, affectedItems: Self.isRegularFile(plistPath) ? [plistPath] : [])

        case .pkgutilForget(let packageID):
            let info = await execute(Executables.pkgutil, ["--pkg-info", packageID], timeout: timeouts.standard)
            return ToolPreview(command: command, affectedItems: info.succeeded ? [packageID] : [])

        case .tmutilDeleteLocalSnapshot(let date):
            let dates = try await listSnapshotDates()
            guard dates.contains(date) else { return ToolPreview(command: command, affectedItems: []) }
            ledger.record([(Self.snapshotKey(date), "present")])
            return ToolPreview(command: command, affectedItems: ["com.apple.TimeMachine.\(date).local"])

        case .dockerSystemPrune:
            guard let docker = dockerExecutable() else { throw notInstalled("docker") }
            let df = await execute(docker, ["system", "df", "--format", "{{json .}}"], environment: dockerEnvironment(docker),
                                   timeout: timeouts.standard)
            guard df.succeeded else { throw failure("docker system df", df) }
            return ToolPreview(command: command, affectedItems: ToolOutputParser.dockerDiskUsage(df.stdoutText))

        case .brewCleanup:
            guard let brew = Self.firstExecutable(Executables.brewCandidates) else { throw notInstalled("brew") }
            let dry = await execute(brew, ["cleanup", "--prune=all", "--dry-run"], environment: Self.brewEnvironment,
                                    timeout: timeouts.standard)
            guard dry.succeeded else { throw failure("brew cleanup --prune=all --dry-run", dry) }
            let parsed = ToolOutputParser.brewCleanupDryRun(dry.stdoutText + "\n" + dry.stderrText)
            return ToolPreview(command: command, affectedItems: parsed.items, estimatedBytes: parsed.bytes)

        case .flushDNSCache:
            return ToolPreview(command: command, affectedItems: ["Directory Services cache (dscacheutil -flushcache)"])

        case .reindexSpotlight(let volumePath):
            return ToolPreview(command: command, affectedItems: [volumePath])

        case .unregisterClassicLoginItem(let itemID, let url):
            let match = currentBrokenEntry(itemID: itemID, url: url)
            return ToolPreview(command: command, affectedItems: match.map { [$0.name] } ?? [])
        }
    }

    // MARK: ToolRunning · run

    public func run(_ command: ToolCommand) async -> ToolResult {
        let started = ContinuousClock.now
        if Self.isDestructive(command), isTestProcess, !allowDestructiveInTests {
            return result(command, started, status: Status.refusedInTestProcess, notes: ["refused in test process"])
        }
        if let reason = Self.invalidArgument(in: command) {
            return result(command, started, status: Status.invalidArguments, notes: [reason])
        }
        if Self.needsAdministrator(command) {
            return result(command, started, status: Status.needsAdministrator, notes: ["needs administrator"])
        }
        let outcome: ToolResult
        switch command {
        case .simctlDelete(let udids):
            outcome = await deleteDevices(udids, set: .standard, command: command, started: started)
        case .simctlPreviewsDelete(let udids):
            outcome = await deleteDevices(udids, set: .previews, command: command, started: started)
        case .simctlRuntimeDelete(let identifier, let dryRun):
            outcome = dryRun
                ? result(command, started, output: await execute(Executables.xcrun, Self.runtimeDryRunArguments(identifier),
                                                                timeout: timeouts.standard))
                : await deleteRuntime(identifier, command: command, started: started)
        case .launchctlBootout(let domain, let label):
            outcome = await bootout(domain: domain, label: label, command: command, started: started)
        case .launchctlBootstrap(let domain, let plistPath):
            guard Self.isRegularFile(plistPath) else {
                return result(command, started, status: Status.changedSinceReview, notes: ["\(plistPath) is gone"])
            }
            outcome = result(command, started, output: await execute(
                Executables.launchctl, ["bootstrap", domain.name, plistPath], timeout: timeouts.standard))
        case .tmutilDeleteLocalSnapshot(let date):
            outcome = await deleteSnapshot(date, command: command, started: started)
        case .dockerSystemPrune:
            guard let docker = dockerExecutable() else {
                return result(command, started, status: Status.notInstalled, notes: ["docker not found"])
            }
            outcome = result(command, started, output: await execute(
                docker, ["system", "prune", "-f"], environment: dockerEnvironment(docker), timeout: timeouts.standard))
        case .brewCleanup:
            guard let brew = Self.firstExecutable(Executables.brewCandidates) else {
                return result(command, started, status: Status.notInstalled, notes: ["brew not found"])
            }
            outcome = result(command, started, output: await execute(
                brew, ["cleanup", "--prune=all"], environment: Self.brewEnvironment, timeout: timeouts.standard))
        case .flushDNSCache:
            let out = await execute(Executables.dscacheutil, ["-flushcache"], timeout: timeouts.standard)
            outcome = result(command, started, output: out,
                             notes: ["skipped `killall -HUP mDNSResponder`: needs administrator"])
        case .pkgutilForget, .reindexSpotlight:
            // Unreachable: needsAdministrator(_:) refused both above. Kept explicit so a new case cannot slip through.
            return result(command, started, status: Status.needsAdministrator, notes: ["needs administrator"])
        case .unregisterClassicLoginItem(let itemID, let url):
            outcome = unregisterClassicLoginItem(itemID: itemID, url: url, command: command, started: started)
        }
        Log.dispose.notice("tool \(Self.describe(command), privacy: .private) -> \(outcome.exitStatus) in \(outcome.durationSeconds, format: .fixed(precision: 2))s")
        return outcome
    }

    public func launchdJobPlistPath(domain: LaunchdDomain, label: String) async -> String? {
        guard Self.isLaunchdLabel(label) else { return nil }
        let out = await execute(Executables.launchctl, ["print", domain.target(label: label)], timeout: timeouts.standard)
        guard out.succeeded else { return nil }
        return ToolOutputParser.launchdPlistPath(fromPrint: out.stdoutText)
    }

    public func launchdDomainState(_ domain: LaunchdDomain) async -> LaunchdDomainState {
        let printed = await execute(Executables.launchctl, ["print", domain.name], timeout: timeouts.standard)
        guard printed.succeeded else { return .unreadable }
        let services = ToolOutputParser.launchdServices(fromPrint: printed.stdoutText)
        let disabledOut = await execute(Executables.launchctl, ["print-disabled", domain.name], timeout: timeouts.standard)
        let switches = disabledOut.succeeded ? ToolOutputParser.launchdDisabled(fromPrintDisabled: disabledOut.stdoutText)
            : (disabled: Set<String>(), enabled: Set<String>())
        return LaunchdDomainState(services: Dictionary(services.map { ($0.label, $0) }, uniquingKeysWith: { a, _ in a }),
                                  disabled: switches.disabled, enabled: switches.enabled)
    }

    // MARK: Simulators

    enum DeviceSet: Sendable {
        case standard, previews

        var listArguments: [String] {
            switch self {
            case .standard: ["simctl", "list", "-j", "devices"]
            case .previews: ["simctl", "--set", "previews", "list", "-j", "devices"]
            }
        }

        func deleteArguments(_ udids: [String]) -> [String] {
            switch self {
            case .standard: ["simctl", "delete"] + udids
            case .previews: ["simctl", "--set", "previews", "delete"] + udids
            }
        }

        func key(_ udid: String) -> String {
            switch self {
            case .standard: "simctl.default.\(udid)"
            case .previews: "simctl.previews.\(udid)"
            }
        }
    }

    /// `--dry-run` goes BEFORE the identifier: should a future simctl stop parsing options after the positional, the
    /// flag would be taken as an (unknown) identifier and fail, never silently ignored.
    static func runtimeDryRunArguments(_ identifier: String) -> [String] {
        ["simctl", "runtime", "delete", "--dry-run", identifier]
    }

    private func listDevices(_ set: DeviceSet) async throws(GlintError) -> [ToolOutputParser.DeviceRow] {
        let out = await execute(Executables.xcrun, set.listArguments, timeout: timeouts.standard)
        if !out.succeeded {
            if Self.simctlMissing(out) { return [] }
            // The previews set exists only once Xcode Previews ran: "Provided set path does not exist".
            if set == .previews, out.status != 0, out.stderrText.contains("set path does not exist") { return [] }
            throw failure("xcrun " + set.listArguments.joined(separator: " "), out)
        }
        return try ToolOutputParser.simctlDevices(out.stdout)
    }

    /// simctl's `isAvailable == false` also covers devices whose runtime is merely unmounted, still loading, or hidden
    /// by an older xcode-select. Only a device whose runtime is in neither `simctl list runtimes` (any availability)
    /// nor the disk images is orphaned: nothing could bring it back, so it may be offered as junk.
    static func orphanedDevices(_ devices: [SimulatorDevice], knownRuntimes: Set<String>) -> [SimulatorDevice] {
        devices.filter { !$0.isAvailable && !knownRuntimes.contains($0.runtime) }
    }

    /// Runtime identifiers from `simctl list -j runtimes` plus the runtimeIdentifier of every disk image, usable or not.
    private func knownRuntimeIdentifiers() async throws(GlintError) -> Set<String> {
        let args = ["simctl", "list", "-j", "runtimes"]
        let out = await execute(Executables.xcrun, args, timeout: timeouts.standard)
        var known: Set<String> = []
        if out.succeeded {
            known = try ToolOutputParser.simctlRuntimeIdentifiers(out.stdout)
        } else if !Self.simctlMissing(out) {
            throw failure("xcrun " + args.joined(separator: " "), out)
        }
        for row in try await listRuntimes() { if let id = row.runtimeIdentifier { known.insert(id) } }
        return known
    }

    private func listRuntimes() async throws(GlintError) -> [ToolOutputParser.RuntimeRow] {
        let args = ["simctl", "runtime", "list", "-j"]
        let out = await execute(Executables.xcrun, args, timeout: timeouts.standard)
        if !out.succeeded {
            if Self.simctlMissing(out) { return [] }
            throw failure("xcrun " + args.joined(separator: " "), out)
        }
        return try ToolOutputParser.simctlRuntimes(out.stdout)
    }

    /// No xcrun, or xcrun without simctl (Command Line Tools only): there is nothing to list.
    static func simctlMissing(_ out: ProcessOutput) -> Bool {
        out.status == Status.notInstalled
            || (out.status == 72 && out.stderrText.contains("unable to find utility"))
    }

    private func previewDevices(_ udids: [String], set: DeviceSet, command: ToolCommand) async throws(GlintError) -> ToolPreview {
        let rows = try await listDevices(set)
        let byID = Dictionary(rows.map { ($0.device.id, $0) }, uniquingKeysWith: { a, _ in a })
        let found = Self.unique(udids).compactMap { byID[$0] }
        ledger.record(found.map { (set.key($0.device.id), Self.fingerprint($0.device)) })
        let sizes = found.compactMap(\.dataBytes)
        return ToolPreview(
            command: command,
            affectedItems: found.map { "\($0.device.name) (\(ToolOutputParser.runtimeDisplayName($0.device.runtime)), \($0.device.state)) \($0.device.id)" },
            estimatedBytes: sizes.isEmpty ? nil : sizes.reduce(0, +))
    }

    private func deleteDevices(_ udids: [String], set: DeviceSet, command: ToolCommand,
                               started: ContinuousClock.Instant) async -> ToolResult {
        let rows: [ToolOutputParser.DeviceRow]
        do {
            rows = try await listDevices(set)
        } catch {
            return result(command, started, error: error, context: "re-list before delete failed")
        }
        let byID = Dictionary(rows.map { ($0.device.id, $0.device) }, uniquingKeysWith: { a, _ in a })
        // The default set only ever loses orphaned devices: a runtime that is back (remounted, another Xcode selected)
        // makes the device worth keeping whatever the review saw.
        var known: Set<String> = []
        if set == .standard {
            do { known = try await knownRuntimeIdentifiers() } catch {
                return result(command, started, error: error, context: "runtime re-list before delete failed")
            }
        }
        var keep: [String] = []
        var notes: [String] = []
        for udid in Self.unique(udids) {
            guard let current = byID[udid] else { notes.append("skipped \(udid): no longer listed"); continue }
            if current.state.lowercased() != "shutdown" {
                notes.append("skipped \(udid): \(current.state)")
                continue
            }
            if set == .standard, current.isAvailable || known.contains(current.runtime) {
                notes.append("skipped \(udid): runtime present again (\(current.runtime))")
                continue
            }
            if let baseline = ledger.baseline(set.key(udid)) {
                if baseline != Self.fingerprint(current) {
                    notes.append("skipped \(udid): changed since review")
                    continue
                }
            } else if set == .standard, current.isAvailable {
                notes.append("skipped \(udid): available and never reviewed")
                continue
            }
            keep.append(udid)
        }
        guard !keep.isEmpty else { return result(command, started, status: Status.changedSinceReview, notes: notes) }
        let out = await execute(Executables.xcrun, set.deleteArguments(keep), timeout: timeouts.standard)
        ledger.forget(keep.map(set.key))
        return result(command, started, output: out, notes: notes)
    }

    private func deleteRuntime(_ identifier: String, command: ToolCommand, started: ContinuousClock.Instant) async -> ToolResult {
        let rows: [ToolOutputParser.RuntimeRow]
        do {
            rows = try await listRuntimes()
        } catch {
            return result(command, started, error: error, context: "re-list before delete failed")
        }
        guard let row = rows.first(where: { $0.device.id == identifier }) else {
            return result(command, started, status: Status.changedSinceReview, notes: ["skipped \(identifier): no longer listed"])
        }
        if !row.deletable {
            return result(command, started, status: Status.changedSinceReview, notes: ["skipped \(identifier): not deletable"])
        }
        if let baseline = ledger.baseline(Self.runtimeKey(identifier)) {
            if baseline != Self.fingerprint(row) {
                return result(command, started, status: Status.changedSinceReview,
                              notes: ["skipped \(identifier): changed since review (now \(row.rawState))"])
            }
        } else if !row.isUnusable {
            return result(command, started, status: Status.changedSinceReview,
                          notes: ["skipped \(identifier): usable and never reviewed"])
        }
        let out = await execute(Executables.xcrun, ["simctl", "runtime", "delete", identifier],
                                timeout: timeouts.runtimeDelete)
        ledger.forget([Self.runtimeKey(identifier)])
        return result(command, started, output: out)
    }

    // MARK: launchd

    private func bootout(domain: LaunchdDomain, label: String, command: ToolCommand,
                         started: ContinuousClock.Instant) async -> ToolResult {
        let target = domain.target(label: label)
        guard let current = await launchdJobPlistPath(domain: domain, label: label) else {
            return result(command, started, status: Status.changedSinceReview, notes: ["\(target) is not loaded"])
        }
        if let reviewed = ledger.baseline(Self.launchdKey(target)), reviewed != current {
            return result(command, started, status: Status.changedSinceReview,
                          notes: ["\(target) now loads \(current), reviewed \(reviewed)"])
        }
        let out = await execute(Executables.launchctl, ["bootout", target], timeout: timeouts.standard)
        ledger.forget([Self.launchdKey(target)])
        return result(command, started, output: out)
    }

    // MARK: Time Machine

    private func listSnapshotDates() async throws(GlintError) -> [String] {
        let out = await execute(Executables.tmutil, ["listlocalsnapshots", "/"], timeout: timeouts.standard)
        guard out.succeeded else { throw failure("tmutil listlocalsnapshots /", out) }
        return ToolOutputParser.localSnapshotDates(out.stdoutText)
    }

    private func deleteSnapshot(_ date: String, command: ToolCommand, started: ContinuousClock.Instant) async -> ToolResult {
        let dates: [String]
        do {
            dates = try await listSnapshotDates()
        } catch {
            return result(command, started, error: error, context: "re-list before delete failed")
        }
        guard dates.contains(date) else {
            return result(command, started, status: Status.changedSinceReview, notes: ["skipped \(date): no longer listed"])
        }
        let out = await execute(Executables.tmutil, ["deletelocalsnapshots", date], timeout: timeouts.standard)
        ledger.forget([Self.snapshotKey(date)])
        return result(command, started, output: out)
    }

    // MARK: docker / brew

    private func dockerExecutable() -> String? { Self.firstExecutable(Executables.dockerCandidates(home: home)) }

    /// The CLI finds its plugins and credential helpers on PATH, which is minimal in a GUI app.
    private func dockerEnvironment(_ docker: String) -> [String: String] {
        let dir = (docker as NSString).deletingLastPathComponent
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        return ["PATH": dir + ":" + path]
    }

    static func firstExecutable(_ candidates: [String]) -> String? {
        candidates.first { access($0, X_OK) == 0 }
    }

    // MARK: Plumbing

    private func execute(_ executable: String, _ arguments: [String], environment: [String: String] = [:],
                         timeout: Duration) async -> ProcessOutput {
        await ProcessRunner.run(executable, arguments, environment: environment, timeout: timeout)
    }

    private func result(_ command: ToolCommand, _ started: ContinuousClock.Instant, status: Int32,
                        notes: [String] = [], stderr: Data = Data()) -> ToolResult {
        ToolResult(command: command, exitStatus: status,
                   stderrTail: ToolOutputParser.composeTail(notes: notes, stderr: stderr),
                   durationSeconds: started.duration(to: .now).seconds)
    }

    private func result(_ command: ToolCommand, _ started: ContinuousClock.Instant, output: ProcessOutput,
                        notes: [String] = []) -> ToolResult {
        var notes = notes
        var status = output.status
        if let launch = output.launchFailure {
            notes.append(launch)
        } else if output.timedOut {
            notes.append("timed out after \(Int(output.duration.seconds)) s")
            status = Status.timedOut
        }
        return result(command, started, status: status, notes: notes, stderr: output.stderr)
    }

    private func result(_ command: ToolCommand, _ started: ContinuousClock.Instant, error: GlintError,
                        context: String) -> ToolResult {
        if case .toolFailed(_, let status, let stderr) = error {
            return result(command, started, status: status == 0 ? Status.launchFailed : status, notes: [context, stderr])
        }
        return result(command, started, status: Status.launchFailed, notes: [context, "\(error)"])
    }

    private func failure(_ command: String, _ out: ProcessOutput) -> GlintError {
        let status = out.timedOut ? Status.timedOut : out.status
        let message = out.launchFailure ?? (out.timedOut ? "timed out" : ToolOutputParser.tail(out.stderr))
        return .toolFailed(command: command, status: status, stderr: message)
    }

    private func notInstalled(_ tool: String) -> GlintError {
        .toolFailed(command: tool, status: Status.notInstalled, stderr: "\(tool) not found")
    }

    static func isRegularFile(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    static func fingerprint(_ device: SimulatorDevice) -> String {
        "\(device.name)|\(device.runtime)|\(device.state)|\(device.isAvailable)"
    }

    static func fingerprint(_ runtime: ToolOutputParser.RuntimeRow) -> String {
        "\(runtime.rawState)|\(runtime.device.state)|\(runtime.deletable)"
    }

    static func runtimeKey(_ identifier: String) -> String { "runtime.\(identifier)" }
    static func snapshotKey(_ date: String) -> String { "snapshot.\(date)" }
    static func launchdKey(_ target: String) -> String { "launchd.\(target)" }

    /// A short command line for logs and errors.
    public static func describe(_ command: ToolCommand) -> String {
        switch command {
        case .simctlDelete(let udids): "simctl delete " + udids.joined(separator: " ")
        case .simctlPreviewsDelete(let udids): "simctl --set previews delete " + udids.joined(separator: " ")
        case .simctlRuntimeDelete(let id, let dryRun): "simctl runtime delete " + (dryRun ? "--dry-run " : "") + id
        case .launchctlBootout(let domain, let label): "launchctl bootout " + domain.target(label: label)
        case .launchctlBootstrap(let domain, let plist): "launchctl bootstrap \(domain.name) \(plist)"
        case .pkgutilForget(let id): "pkgutil --forget \(id)"
        case .tmutilDeleteLocalSnapshot(let date): "tmutil deletelocalsnapshots \(date)"
        case .dockerSystemPrune: "docker system prune -f"
        case .brewCleanup: "brew cleanup --prune=all"
        case .flushDNSCache: "dscacheutil -flushcache"
        case .reindexSpotlight(let volume): "mdutil -E \(volume)"
        case .unregisterClassicLoginItem(let id, let url): "LSSharedFileListItemRemove \(id) \(url?.absoluteString ?? "-")"
        }
    }
}

extension LaunchdDomain {
    /// "gui/<uid>" or "system".
    var name: String {
        switch self {
        case .gui(let uid): "gui/\(uid)"
        case .system: "system"
        }
    }

    func target(label: String) -> String { "\(name)/\(label)" }
}

/// What each reviewed item looked like when it was last listed or previewed, keyed by tool and identifier.
final class ReviewLedger: Sendable {
    private let entries = Mutex<[String: String]>([:])

    func record(_ pairs: [(String, String)]) {
        entries.withLock { e in for (key, value) in pairs { e[key] = value } }
    }

    func baseline(_ key: String) -> String? { entries.withLock { $0[key] } }

    func forget(_ keys: [String]) {
        entries.withLock { e in for key in keys { e.removeValue(forKey: key) } }
    }
}
