import AppKit
import CoreBluetooth
import Darwin
import Foundation
import GlintCore
import GlintHelperKit
import Synchronization

struct Check: Codable {
    let name: String
    let status: String
    let detail: String
}
struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@MainActor final class Verification {
    let fm = FileManager.default
    let token = UUID().uuidString.lowercased()
    let root: URL
    let child: URL
    let report: URL
    let environment: EngineEnvironment
    let policy: SafetyPolicy
    let ignore: IgnoreListStore
    let log: JSONLDeletionLog
    let disposal: DisposalEngine
    let tools = ToolRunner(timeouts: .init(standard: .seconds(8)))
    let controller = AppProcessController()
    var checks: [Check] = []
    var ownedOutside: [URL] = []
    var trashMoves: [(source: URL, destination: URL, inode: UInt64)] = []
    var children: [Process] = []
    var apps: [NSRunningApplication] = []
    var agentPlist: URL?
    var agentLabel: String { "net.glintfixture.\(token)" }
    var home: URL { environment.home }

    init(child: URL, report: URL) throws {
        self.child = child
        self.report = report
        root = URL(filePath: "/private/tmp/GlintLive-\(token)")
        guard mkdir(root.path, 0o700) == 0 else { throw Failure("exclusive fixture mkdir: \(errno)") }
        environment = .fixture(root: root)
        policy = SafetyPolicy(environment: environment, catalog: RootCatalog(junkRoots: ["fixture": ["~/cache"]]))
        ignore = IgnoreListStore(url: root.appending(path: "ignore.json"))
        log = JSONLDeletionLog(directory: root.appending(path: "logs"))
        disposal = DisposalEngine(policy: policy, ignoreStore: ignore, log: log)
        try fm.createDirectory(at: home.appending(path: "cache"), withIntermediateDirectories: true)
    }

    func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }
    func record(_ name: String, _ status: String, _ detail: String) {
        checks.append(Check(name: name, status: status, detail: detail))
        print("[\(status)] \(name): \(detail)")
        fflush(stdout)
    }
    func check(_ name: String, _ body: () async throws -> String) async {
        do { record(name, "PASS", try await body()) }
        catch { record(name, "FAIL", String(describing: error)) }
    }
    func mkdirExclusive(_ url: URL, outside: Bool = false) throws {
        guard mkdir(url.path, 0o700) == 0 else { throw Failure("exclusive mkdir \(url.path): \(errno)") }
        if outside { ownedOutside.append(url) }
    }
    func write(_ text: String, _ url: URL) throws {
        try Data(text.utf8).write(to: url, options: .withoutOverwriting)
    }
    func inode(_ url: URL) throws -> UInt64 {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { throw Failure("lstat fixture: \(errno)") }
        return st.st_ino
    }
    func candidate(_ url: URL, method: DisposalMethod) throws -> Candidate {
        let allowed = try policy.makeRoot(.junk(category: "fixture", specIndex: 0)).get()
        return try policy.admit(url, root: allowed, origin: .junk(category: "fixture"), disposal: method,
                                ignore: .empty()).get()
    }
    func execute(_ c: Candidate) async throws -> DisposalItemResult {
        let plan = await disposal.plan([c], module: .cleanup, settings: .init(alwaysTrash: false))
        try require(plan.items.count == 1, "disposal plan does not have exactly one fixture")
        for await event in disposal.execute(plan) {
            if case .item(let result) = event { return result }
        }
        throw Failure("no disposal result")
    }
    func rememberTrash(_ result: DisposalItemResult, inode: UInt64) {
        if let path = result.trashedPath {
            trashMoves.append((URL(filePath: result.path), URL(filePath: path), inode))
        }
    }
    func restoreLogged(_ url: URL) async throws {
        guard let record = await log.recent(days: 1).first(where: { $0.path == url.path && $0.phase == .result && $0.outcome == .trashed })
        else { throw Failure("missing Trash result record") }
        _ = try await disposal.putBack(record)
    }

    func files(fixturesOnly: Bool) async {
        await check("permanent removal and symlink containment") {
            let guardFile = root.appending(path: "sentinel")
            try write(token, guardFile)
            let tree = home.appending(path: "cache/remove")
            try mkdirExclusive(tree)
            try write("test cache", tree.appending(path: "data"))
            try fm.createSymbolicLink(at: tree.appending(path: "link"), withDestinationURL: guardFile)
            let result = try await execute(candidate(tree, method: .removePermanently))
            try require(result.outcome == .removed, "\(result)")
            try require(!fm.fileExists(atPath: tree.path), "removed tree still exists")
            try require(try String(contentsOf: guardFile, encoding: .utf8) == token, "symlink target changed")
            return "only fixture tree removed; separate sentinel preserved"
        }
        await check("changed inode refusal") {
            let file = home.appending(path: "cache/race")
            try write("original", file)
            let c = try candidate(file, method: .removePermanently)
            try fm.moveItem(at: file, to: home.appending(path: "cache/race-old"))
            try write("replacement", file)
            let result = try await execute(c)
            try require(result.outcome == .failed, "changed fixture was not refused: \(result)")
            try require(try String(contentsOf: file, encoding: .utf8) == "replacement", "replacement changed")
            return "stale candidate refused; replacement retained"
        }
        await check("real Trash move, audit record and put back") {
            let file = home.appending(path: "cache/GlintFixture-\(token).txt")
            try write(token, file)
            let c = try candidate(file, method: .moveToTrash)
            let result = try await execute(c)
            rememberTrash(result, inode: c.fingerprint.inode)
            try require(result.outcome == .trashed, "\(result)")
            try require(!fm.fileExists(atPath: file.path), "source still exists after trash")
            // Use a fresh reader/engine just as after a relaunch, not an in-memory receipt.
            let cold = JSONLDeletionLog(directory: root.appending(path: "logs"))
            let engine = DisposalEngine(policy: policy, ignoreStore: ignore, log: cold)
            guard let saved = await cold.recent(days: 1).first(where: { $0.path == file.path && $0.phase == .result })
            else { throw Failure("cold start did not see the new receipt") }
            try require(await engine.missingTrashEntries([saved]).isEmpty, "fixture incorrectly marked absent")
            _ = try await engine.putBack(saved)
            try require(try inode(file) == c.fingerprint.inode, "restored inode differs")
            try require(await engine.missingTrashEntries([saved]) == [saved], "recheck did not detect restored file")
            try require(try String(contentsOf: file, encoding: .utf8) == token, "put-back content differs")
            return "actual macOS Trash and JSONL result restored the exact inode/content"
        }
        await check("automation Trash and restore without directory access") {
            let source = home.appending(path: "cache/GlintAutomation-\(token).pkg")
            try write(token, source)
            let original = try inode(source)
            let resultURL = Mutex<URL?>(nil)
            let outcome = await AutomationTrash.move(source, cache: false, run: UUID(), log: log) {
                var result: NSURL?
                try FileManager.default.trashItem(at: source, resultingItemURL: &result)
                resultURL.withLock { $0 = result as URL? }
                return result as URL?
            }
            guard let destination = resultURL.withLock({ $0 }) else { throw Failure("missing Trash URL") }
            trashMoves.append((source, destination, original))
            try require(outcome.moved && !outcome.warning, "automation did not verify the Trash receipt")
            let cold = JSONLDeletionLog(directory: root.appending(path: "logs"))
            let rows = await cold.recent(days: 1).filter { $0.path == source.path }
            guard rows.count == 2, let receipt = rows.first(where: { $0.phase == .result }),
                  receipt.trashedPath == destination.path else { throw Failure("missing automation receipt") }
            let engine = DisposalEngine(policy: policy, ignoreStore: ignore, log: cold)
            _ = try await engine.putBack(receipt)
            try require(try inode(source) == original, "automation inode changed")
            try require(try String(contentsOf: source, encoding: .utf8) == token, "automation content changed")
            return "macOS Trash, intent and result, fresh history reader, original inode and content"
        }
        await check("Trash sizing on generated files") {
            let trash = home.appending(path: ".Trash")
            try mkdirExclusive(trash)
            let file = trash.appending(path: "data")
            try Data(repeating: 0x53, count: 65_536).write(to: file, options: .withoutOverwriting)
            try fm.linkItem(at: file, to: trash.appending(path: "hardlink"))
            var st = stat()
            try require(lstat(file.path, &st) == 0, "fixture stat failed")
            let reading = await TrashSizer(environment: environment).userTrash()
            guard case .measured(let bytes, let count, let truncated) = reading.outcome else { throw Failure("\(reading.outcome)") }
            try require(count == 2 && !truncated && bytes == st.st_blocks * 512, "\(reading.outcome)")
            return "two names, one allocated inode counted: \(bytes) bytes"
        }
        if fixturesOnly { return }
        let reading = await TrashSizer(environment: .live()).userTrash()
        switch reading.outcome {
        case .measured: record("real Trash permission", "PASS", "readable; no personal filenames/content recorded")
        case .needsFullDiskAccess: record("real Trash permission", "LIMITED", "macOS requires Full Disk Access; permission unchanged")
        case .unreadable(let code): record("real Trash permission", "LIMITED", "unreadable POSIX \(code); permission unchanged")
        }
    }

    func processes() async {
        await check("real CPU sampling and helper process termination") {
            let worker = root.appending(path: "fixture-worker")
            try fm.copyItem(at: child, to: worker)
            let p = Process()
            p.executableURL = worker
            p.arguments = ["--worker"]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            children.append(p)
            try await Task.sleep(for: .milliseconds(400))
            let scan = await ProcessMonitorService().scan(interval: .seconds(1))
            guard let item = scan.processes.first(where: { $0.pid == p.processIdentifier }) else { throw Failure("worker absent from scan") }
            try require(item.ownerUID == getuid() && item.executablePath == worker.path && item.isActionable,
                        "worker identity/protection mismatch")
            try require(item.cpuCores > 0.5 && item.cpuCores < 1.5,
                        "single busy worker should use roughly one core, measured \(item.cpuCores)")
            await controller.terminateHelpers([item.pid])
            for _ in 0..<30 { if !p.isRunning { break }; try await Task.sleep(for: .milliseconds(100)) }
            try require(!p.isRunning, "worker did not exit after SIGTERM")
            return "only created PID terminated; measured \(String(format: "%.2f", item.cpuCores)) CPU cores"
        }
        for refuses in [false, true] {
            await check(refuses ? "app refusing quit then force quit" : "app graceful quit") {
                let bundle = root.appending(path: "Fixture-\(refuses).app")
                try fm.createDirectory(at: bundle.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
                try fm.copyItem(at: child, to: bundle.appending(path: "Contents/MacOS/GlintFixtureChild"))
                let plist: [String: Any] = ["CFBundleIdentifier": "net.glintfixture.\(token).\(refuses)",
                    "CFBundleExecutable": "GlintFixtureChild", "CFBundleName": "Glint Test Fixture",
                    "CFBundlePackageType": "APPL", "LSUIElement": true]
                try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                    .write(to: bundle.appending(path: "Contents/Info.plist"), options: .withoutOverwriting)
                let config = NSWorkspace.OpenConfiguration()
                config.activates = false
                config.arguments = refuses ? ["--refuse-quit"] : []
                let app = try await NSWorkspace.shared.openApplication(at: bundle, configuration: config)
                apps.append(app)
                try await Task.sleep(for: .milliseconds(600))
                try require(app.bundleURL.map { EngineEnvironment.normalized($0.path) } == EngineEnvironment.normalized(bundle.path),
                            "launched app path differs: \(app.bundleURL?.path ?? "nil") versus \(bundle.path)")
                let outcome = await controller.quit(bundle: bundle, timeout: .milliseconds(700))
                if refuses {
                    try require(outcome == .timedOut || outcome == .refused, "expected refusal, got \(outcome)")
                    let forced = await controller.forceQuit(bundle: bundle)
                    try require(forced == .quit, "force quit: \(forced)")
                } else { try require(outcome == .quit, "quit: \(outcome)") }
                try require(app.isTerminated, "fixture app still running")
                return refuses ? "fixture refused normal quit; explicit force quit ended it" : "NSRunningApplication normal termination succeeded"
            }
        }
    }

    func launchAgent() async {
        await check("user LaunchAgent scan, disable, enable, remove, restore") {
            let directory = home.appending(path: "Library/LaunchAgents")
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let executable = root.appending(path: "fixture-agent")
            try fm.copyItem(at: child, to: executable)
            let plist = directory.appending(path: "\(agentLabel).plist")
            agentPlist = plist
            let content: [String: Any] = ["Label": agentLabel, "ProgramArguments": [executable.path, "--agent"], "RunAtLoad": true]
            try PropertyListSerialization.data(fromPropertyList: content, format: .xml, options: 0).write(to: plist, options: .withoutOverwriting)
            let start = await tools.run(.launchctlBootstrap(domain: .gui(uid: getuid()), plistPath: plist.path))
            try require(start.exitStatus == 0, "bootstrap: \(start)")
            let engine = LoginItemsEngine(environment: environment, policy: policy, tools: tools, disposal: disposal, ignoreStore: ignore)
            for action in [LoginItemAction.disable, .enable, .remove] {
                let scan = await engine.scan()
                guard let item = scan.items.first(where: { $0.label == agentLabel && $0.plistURL?.path == plist.path }) else {
                    throw Failure("own test plist missing from login scan")
                }
                try require(item.availableActions.contains(action), "\(action) unavailable: \(item.state), \(String(describing: item.protection))")
                let plan = await engine.plan([LoginItemRequest(item: item, action: action)])
                try require(plan.steps.count == 1 && plan.refused.isEmpty, "fixture login plan refused: \(plan.refused)")
                var result: LoginItemResult?
                for await event in engine.execute(plan) { if case .item(let value) = event { result = value } }
                if let moved = result?.disposal, let candidate = plan.steps.first?.candidate { rememberTrash(moved, inode: candidate.fingerprint.inode) }
                try require(result?.outcome == .done, "\(action) result: \(String(describing: result))")
                let loaded = await tools.launchdJobPlistPath(domain: .gui(uid: getuid()), label: agentLabel)
                try require(action == .enable ? loaded == plist.path : loaded == nil, "launchd state differs after \(action)")
            }
            try require(!fm.fileExists(atPath: plist.path), "removed agent plist still present")
            try await restoreLogged(plist)
            try require(fm.fileExists(atPath: plist.path), "agent plist not restored")
            return "real gui/\(getuid()) job disabled, enabled, booted out, trashed and put back; no job left loaded"
        }
    }

    func helper() async {
        let client = HelperClient(timeout: .seconds(8))
        let ping = await client.perform(.ping)
        guard case .ok = ping else {
            record("registered helper XPC", "LIMITED", "\(ping)")
            return
        }
        record("registered helper XPC", "PASS", "signed client reached existing daemon; no registration changes")
        await check("helper cache removal with inode and symlink guards") {
            let cache = URL(filePath: "/Library/Caches/net.glintfixture.\(token)")
            try mkdirExclusive(cache, outside: true)
            let sentinel = root.appending(path: "helper-sentinel")
            try write(token, sentinel)
            try write("cache fixture", cache.appending(path: "data"))
            try fm.createSymbolicLink(at: cache.appending(path: "link"), withDestinationURL: sentinel)
            let ino = try inode(cache)
            let bad = await client.perform(.remove(items: [HelperPath(path: cache.path, kind: .systemCacheEntry, inode: ino &+ 1)]))
            guard case .items(let refused) = bad, refused.count == 1, refused[0].outcome == .refused else {
                throw Failure("daemon did not refuse wrong inode: \(bad)")
            }
            try require(fm.fileExists(atPath: cache.path), "wrong-inode request changed cache")
            let good = await client.perform(.remove(items: [HelperPath(path: cache.path, kind: .systemCacheEntry, inode: ino)]))
            guard case .items(let answers) = good, answers.count == 1, answers[0].outcome == .done else { throw Failure("helper remove: \(good)") }
            try require(!fm.fileExists(atPath: cache.path), "cache remains")
            try require(try String(contentsOf: sentinel, encoding: .utf8) == token, "symlink sentinel changed")
            return "actual helper removed only fresh user-owned /Library/Caches entry; daemon refused wrong inode and sentinel preserved"
        }
        // FileManager.trashItem grants access to its own result. A helper's rename into Trash does not grant the
        // client that access: without FDA a direct restore fails (2026-11-03). The helper's own `restore` (protocol 3)
        // is the way back, so this check needs no FDA: the Trash entry is never read by this process.
        await check("helper app Trash and helper restore") {
            let app = URL(filePath: "/Applications/GlintVerification-\(token).app")
            let trashPath = URL.homeDirectory.appending(path: ".Trash").path
            try mkdirExclusive(app, outside: true)
            try write(token, app.appending(path: "fixture-marker"))
            let ino = try inode(app)
            let item = HelperPath(path: app.path, kind: .appBundle, inode: ino)
            let reply = await client.perform(.trash(items: [item], ownerUID: getuid(), trashPath: trashPath))
            guard case .items(let answers) = reply, answers.count == 1, answers[0].outcome == .done,
                  let destination = answers[0].trashedPath else { throw Failure("helper trash: \(reply)") }
            trashMoves.append((app, URL(filePath: destination), ino))
            try require(!fm.fileExists(atPath: app.path), "helper app source still exists")
            let wrong = await client.perform(.restore(item: HelperPath(path: app.path, kind: .appBundle, inode: ino &+ 1),
                                                      trashedPath: destination, ownerUID: getuid(), trashPath: trashPath))
            guard case .items(let refused) = wrong, refused.count == 1, refused[0].outcome == .refused else {
                throw Failure("daemon did not refuse a restore with the wrong inode: \(wrong)")
            }
            try require(!fm.fileExists(atPath: app.path), "wrong-inode restore changed the original path")
            let restored = await client.perform(.restore(item: item, trashedPath: destination, ownerUID: getuid(), trashPath: trashPath))
            guard case .items(let back) = restored, back.count == 1, back[0].outcome == .done else { throw Failure("helper restore: \(restored)") }
            try require(try inode(app) == ino, "restored app inode differs")
            try require(try String(contentsOf: app.appending(path: "fixture-marker"), encoding: .utf8) == token, "restored marker differs")
            var st = stat()
            try require(lstat(app.path, &st) == 0 && st.st_uid == getuid(), "restored bundle is not the user's")
            let again = await client.perform(.restore(item: item, trashedPath: destination, ownerUID: getuid(), trashPath: trashPath))
            guard case .items(let gone) = again, gone.count == 1, gone[0].outcome == .vanished else { throw Failure("second restore: \(again)") }
            return "fresh user-owned /Applications bundle moved by the real helper to Trash and put back by the helper's restore without FDA; wrong inode refused; owner unchanged; root-owned and single-file cases not covered"
        }
    }

    func bluetooth() async {
        guard CBManager.authorization == .allowedAlways else {
            record("Bluetooth battery hardware", "LIMITED", "existing authorization is \(CBManager.authorization.rawValue); no permission prompt requested")
            return
        }
        let devices = await BluetoothDevicesService().devices()
        let batteries = devices.compactMap(\.batteryPercent)
        record("Bluetooth battery hardware", batteries.isEmpty ? "LIMITED" : "PASS", "read-only service returned \(devices.count) devices and \(batteries.count) battery readings; private getter versus registry source not isolated; no names or addresses recorded")
    }

    func cleanup() async {
        // Every action here is limited to paths created exclusively by this run or exact returned Trash inodes.
        if let plist = agentPlist,
           await tools.launchdJobPlistPath(domain: .gui(uid: getuid()), label: agentLabel) == plist.path {
            _ = try? await tools.preview(.launchctlBootout(domain: .gui(uid: getuid()), label: agentLabel))
            _ = await tools.run(.launchctlBootout(domain: .gui(uid: getuid()), label: agentLabel))
        }
        for app in apps where !app.isTerminated { _ = app.forceTerminate() }
        for p in children where p.isRunning { p.terminate() }
        await check("fixture cleanup") {
            try await Task.sleep(for: .milliseconds(500))
            try require(await tools.launchdJobPlistPath(domain: .gui(uid: getuid()), label: agentLabel) == nil, "test job is still loaded")
            try require(apps.allSatisfy(\.isTerminated) && children.allSatisfy { !$0.isRunning }, "test process remains")
            for move in trashMoves {
                if let current = try? inode(move.destination) {
                    try require(current == move.inode, "Trash destination changed; refusing cleanup")
                    try require(!fm.fileExists(atPath: move.source.path), "both source and Trash destination exist; refusing cleanup")
                    try require(rename(move.destination.path, move.source.path) == 0, "fixture recovery needs Finder: \(move.destination.path); POSIX \(errno)")
                }
            }
            for url in ownedOutside where fm.fileExists(atPath: url.path) {
                try require(url.lastPathComponent.contains(token), "cleanup path has no run token")
                try fm.removeItem(at: url)
            }
            try fm.removeItem(at: root)
            try require(!fm.fileExists(atPath: root.path) && ownedOutside.allSatisfy { !fm.fileExists(atPath: $0.path) }, "fixture paths remain")
            return "test apps/processes/launchd job/Trash items/cache/bundles/temp directory removed"
        }
    }

    func run(fixturesOnly: Bool) async throws {
        print("Fixture run: \(token); root: \(root.path)")
        await files(fixturesOnly: fixturesOnly)
        await processes()
        await launchAgent()
        await classicLoginItem()
        if !fixturesOnly {
            await helper()
            await bluetooth()
        }
        await cleanup()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(checks).write(to: report, options: .withoutOverwriting)
        print("Report: \(report.path)")
    }
}

@main struct Main {
    @MainActor static func main() async {
        guard CommandLine.arguments.count == 4, ["--run-fixtures", "--beta-fixtures"].contains(CommandLine.arguments[1]) else {
            print("Usage: glint-live-verify --beta-fixtures|--run-fixtures /absolute/GlintFixtureChild /absolute/new-report.json")
            exit(64)
        }
        do {
            let runner = try Verification(child: URL(filePath: CommandLine.arguments[2]), report: URL(filePath: CommandLine.arguments[3]))
            try await runner.run(fixturesOnly: CommandLine.arguments[1] == "--beta-fixtures")
            exit(runner.checks.contains { $0.status == "FAIL" } ? 1 : 0)
        } catch { print("Verifier failed: \(error)"); exit(1) }
    }
}
