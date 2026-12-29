// glint-dev: read-only engine smoke runs on the real Mac. Usage:
//   swift run glint-dev junk [category ...]     scan the junk catalog (all enabled categories by default)
//   swift run glint-dev map [path]              disk map scan of ~ (or a folder) and the top-level breakdown
//   swift run glint-dev clutter                  large / old / duplicate files under ~
//   swift run glint-dev apps                     the installed-app catalog
//   swift run glint-dev index [--no-receipts]     the library index (entries, launchd jobs, receipts)
//   swift run glint-dev resources <id|name>      one app's related files with rule, score and size
//   swift run glint-dev leftovers                 files whose app is gone, grouped by owner
//   swift run glint-dev perf                      maintenance tasks and login / background items (Performance)
//   swift run glint-dev purgeable estimate        CSDiskSpace recovery estimate of / and the volume's capacities
//   swift run glint-dev purgeable recover <bytes> [--yes]
//                                                 asks macOS to free <bytes> of purgeable space (only with --yes)
// Nothing here deletes anything except `purgeable recover --yes`, which lets macOS purge its own purgeable space.
import Foundation
import GlintCore

func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
func out(_ s: String) { FileHandle.standardOutput.write(Data((s + "\n").utf8)) }

let environment = EngineEnvironment.live()
_ = IOPolicy.applyProcessDefaults()
let policy = SafetyPolicy(environment: environment, catalog: RootCatalog(junkRoots: GlintJunkCatalog.catalog.rootCatalog))
let volumeTargets = await VolumeService().scanTargets()
policy.registerVolumes(volumeTargets)
let args = Array(CommandLine.arguments.dropFirst())
let command = args.first ?? "junk"
let clock = ContinuousClock()

switch command {
case "security":
    for check in await SecurityStatusService().check() {
        out("\(check.kind.rawValue): \(check.state.rawValue)")
    }
case "junk":
    for t in volumeTargets { out("volume \(t.name) \(t.url.path(percentEncoded: false)) \(t.identity?.fsTypeName ?? "?") deletion=\(t.deletion)") }
    let wanted = args.count > 1 ? Array(args.dropFirst()) : GlintJunkCatalog.catalog.filter(\.enabledByDefault).map(\.id)
    let scanner = JunkScanner(catalog: GlintJunkCatalog.catalog, policy: policy, tools: ToolRunner(),
                              electronApps: ElectronAppFinder(environment: environment))
    let fda = await PermissionService(environment: environment).fullDiskAccess()
    out("Full Disk Access: \(fda)")
    let start = clock.now
    var total: Int64 = 0, smart: Int64 = 0
    for await event in scanner.scan(JunkScanRequest(categories: wanted, ignore: .empty(), fullDiskAccess: fda)) {
        switch event {
        case .categoryStarted(let id): out("▶ \(id)")
        case .progress: break
        case .categoryFinished(let r):
            total += r.totalBytes; smart += r.smartSelectedBytes
            out("  \(r.id): \(r.items.count) items, \(bytes(r.totalBytes)) (smart \(bytes(r.smartSelectedBytes))), access \(r.access), refused \(r.refusedCount), issues \(r.issues.total)\(r.redirectedTo.map { ", redirected → \($0)" } ?? "")")
            for item in r.items.prefix(4) {
                out("     \(item.isSmartSelected ? "☑" : "☐") \(bytes(item.allocatedBytes).padding(toLength: 10, withPad: " ", startingAt: 0)) \(item.displayName)\(item.uncheckedReason.map { "  (\($0))" } ?? "")")
            }
            if let first = r.refused.first { out("     refused e.g. \(first.path): \(first.refusal)") }
        case .finished(let r):
            out("Σ \(bytes(r.totalBytes)) found, \(bytes(r.smartSelectedBytes)) smart-selected, \(r.categories.count) categories in \(clock.now - start)")
        }
    }
case "map":
    let path = args.count > 1 ? args[1] : environment.homePath
    let scanner = DiskScanner(policy: policy)
    let start = clock.now
    let request = ScanRequest(root: .folder(URL(filePath: path)), fullDiskAccess: await PermissionService(environment: environment).fullDiskAccess(),
                              ignore: .empty(), deny: policy.hardDeny)
    for await event in scanner.scan(request) {
        switch event {
        case .progress(let p):
            out("  … \(p.files) files, \(p.directories) dirs, \(bytes(p.allocatedBytes)), \(p.unreadable) unreadable, \(p.elapsed)")
        case .failed(let f): out("FAILED: \(f)")
        case .finished(let tree):
            out("tree: \(tree.nodes.count) nodes, \(bytes(tree.nodes[Int(tree.root)].allocatedBytes)) in \(clock.now - start); issues \(tree.issues.total) (FDA \(tree.issues.needsFullDiskAccess), SIP \(tree.issues.systemProtected), perm \(tree.issues.permissionDenied), dataless \(tree.issues.notDownloaded)); hard-link dups \(tree.hardLinkDuplicates)")
            let root = try policy.makeRoot(.diskMapHome).get()
            let session = MapSession(tree: tree, root: root, policy: policy, ignore: .empty())
            for row in await session.children(of: tree.root, limit: 12) {
                out("  \(bytes(row.bytes).padding(toLength: 10, withPad: " ", startingAt: 0)) \(row.name)  [\(row.itemCount) items]\(row.protection.map { " 🔒\($0)" } ?? "")\(row.isSelectable ? "" : " (view)")")
            }
        }
    }
case "clutter":
    let scanner = ClutterScanner(policy: policy)
    let start = clock.now
    for await event in scanner.scan(ClutterRequest(ignore: .empty())) {
        switch event {
        case .progress(let p): if p.phase != .walking || p.filesSeen % 50_000 == 0 { out("  … \(p.phase) files \(p.filesSeen) large \(p.largeFound) old \(p.oldFound) dupCandidates \(p.duplicateCandidates)") }
        case .finished(let r):
            out("clutter: \(r.files.count) files (large \(bytes(r.largeBytes)), old \(bytes(r.oldBytes))), \(r.duplicateGroups.count) duplicate groups reclaimable \(bytes(r.duplicateReclaimableBytes)) in \(clock.now - start); issues \(r.issues.total), refused \(r.refused.count)")
            for f in r.files.prefix(10) { out("  \(bytes(f.candidate.allocatedBytes).padding(toLength: 10, withPad: " ", startingAt: 0)) \(f.kinds.map(\.rawValue).sorted().joined(separator: ",")) \(f.candidate.path)") }
            for g in r.duplicateGroups.prefix(5) { out("  dup ×\(g.files.count) \(bytes(g.bytesEach)): \(g.files.first ?? "")") }
        }
    }
case "apps":
    let service = AppCatalogService(environment: environment)
    let start = clock.now
    var apps: [InstalledApp] = []
    var updates = 0
    for await event in service.scan() {
        switch event {
        case .listed(let list):
            apps = list
            out("listed \(list.count) apps in \(clock.now - start)")
        case .updated(let app):
            updates += 1
            if let i = apps.firstIndex(where: { $0.id == app.id }) { apps[i] = app }
        case .finished(let n): out("enriched \(updates)/\(n) in \(clock.now - start)")
        case .failed(let e): out("failed: \(e)")
        }
    }
    let bySource = Dictionary(grouping: apps, by: \.source).mapValues(\.count)
    let byRemovability = Dictionary(grouping: apps, by: \.removability).mapValues(\.count)
    out("sources: \(bySource)  removability: \(byRemovability)")
    out("signed: \(apps.filter { $0.signing != nil }.count), anchor apple: \(apps.filter { $0.signing?.satisfiesAnchorApple == true }.count), with lastUsed: \(apps.filter { $0.lastUsed != nil }.count), with dateAdded: \(apps.filter { $0.dateAdded != nil }.count)")
    let df = DateFormatter(); df.dateStyle = .short; df.timeStyle = .none
    for app in apps.sorted(by: { ($0.bundleBytes ?? 0) > ($1.bundleBytes ?? 0) }).prefix(12) {
        out("  \(bytes(app.bundleBytes ?? 0).padding(toLength: 10, withPad: " ", startingAt: 0)) \(app.name) [\(app.bundleID ?? "-")] \(app.source) \(app.removability) vendor=\(app.vendor ?? "-") used=\(app.lastUsed.map(df.string) ?? "-") embedded=\(app.embeddedBundleIDs.count)")
    }
    let unused = apps.filter { $0.isUnused(now: Date(), thresholdDays: 180) }
    out("unused 180d: \(unused.count): \(unused.prefix(8).map(\.name))")
case "resources", "leftovers", "index":
    // Read-only Applications-engine smoke runs: the library index, one app's resources, or the orphan groups.
    let catalogService = AppCatalogService(environment: environment)
    let indexer = LibraryIndexer(environment: environment, bomLister: ReceiptService.bomLister,
                                 includeReceipts: !args.contains("--no-receipts"))
    let finder = ResourceFinder(policy: policy, environment: environment, indexer: indexer,
                                fullDiskAccess: { await PermissionService(environment: environment).fullDiskAccess() },
                                appExists: { await AppLookupService.appExists(bundleID: $0) })
    let start = clock.now
    var apps: [InstalledApp] = []
    for await event in catalogService.scan() {
        switch event {
        case .listed(let list): apps = list
        case .updated(let app): if let i = apps.firstIndex(where: { $0.id == app.id }) { apps[i] = app }
        default: break
        }
    }
    out("catalog: \(apps.count) apps in \(clock.now - start)")
    let indexStart = clock.now
    let index = try await finder.buildIndex()
    out("index: \(index.entries.count) entries, \(index.launchdJobs.count) launchd jobs, \(index.receipts.receipts.count) receipts in \(clock.now - indexStart)")
    if command == "index" {
        for (location, access) in index.access.sorted(by: { $0.key.rawValue < $1.key.rawValue }) where access != .readable {
            out("  \(location.rawValue): \(access)")
        }
    } else if command == "resources" {
        let needle = args.dropFirst().first { !$0.hasPrefix("--") }?.lowercased() ?? ""
        let targets = apps.filter { $0.bundleID == needle || $0.name.lowercased() == needle || needle.isEmpty }
        for app in targets.prefix(needle.isEmpty ? 5 : 1) {
            let resources = await finder.resources(for: app, in: index, catalog: apps, ignore: .empty())
            var sizes: [LocationKey: ByteCount] = [:]
            for await update in finder.sizes(of: resources) { sizes[update.resourceID] = update.bytes }
            out("\(app.name) [\(app.bundleID ?? "-")] \(app.removability): \(resources.count) resources, \(bytes(sizes.values.reduce(0, +)))")
            for r in resources.sorted(by: { (sizes[$0.id] ?? 0) > (sizes[$1.id] ?? 0) }) {
                let flags = [r.isPreselected(mode: .uninstall) ? "✓" : " ", r.needsAdmin ? "admin" : "", r.tccProtected ? "tcc" : "",
                             r.refusal.map { "refused:\($0)" } ?? "", r.sharedWith.isEmpty ? "" : "shared:\(r.sharedWith.count)"]
                out("  \(flags[0]) \(bytes(sizes[r.id] ?? 0).padding(toLength: 10, withPad: " ", startingAt: 0)) \(r.kind.rawValue.padding(toLength: 18, withPad: " ", startingAt: 0)) \(r.score) \(r.evidence.first?.rule.rawValue ?? "-") \(r.id) \(flags.dropFirst().filter { !$0.isEmpty }.joined(separator: " "))")
            }
        }
    } else {
        let groups = await finder.leftovers(in: index, catalog: apps, ignore: .empty())
        var sizes: [LocationKey: ByteCount] = [:]
        for await update in finder.sizes(of: groups.flatMap(\.resources)) { sizes[update.resourceID] = update.bytes }
        let sized = groups.map { LeftoverFinder.withSizes($0, sizes: sizes) }.sorted { $0.totalBytes > $1.totalBytes }
        out("leftovers: \(sized.count) groups, \(bytes(sized.reduce(0) { $0 + $1.totalBytes })) in \(clock.now - start)")
        for g in sized.prefix(40) {
            out("  \(bytes(g.totalBytes).padding(toLength: 10, withPad: " ", startingAt: 0)) \(g.strength.rawValue.padding(toLength: 6, withPad: " ", startingAt: 0)) \(g.displayName) [\(g.id)] \(g.resources.count) items: \(g.resources.prefix(3).map { ($0.id as NSString).lastPathComponent })")
        }
    }
case "perf":
    // Read-only Performance smoke: the maintenance tasks and every login / background item with its state.
    let tools = ToolRunner(home: environment.home)
    let start = clock.now
    let maintenance = await MaintenanceScanner(tools: tools).scan()
    for task in maintenance.tasks {
        var detail = ""
        if let p = task.purgeable { detail = " purgeable \(bytes(p.purgeable)) (available \(bytes(p.available)), important \(bytes(p.availableImportant)))" }
        if !task.snapshots.isEmpty { detail = " " + task.snapshots.map { $0.id }.joined(separator: ", ") }
        out("task \(task.id.rawValue): \(task.availability)\(detail)")
    }
    out("maintenance in \(clock.now - start)")
    let catalogStart = clock.now
    let apps = AppCatalogService(environment: environment).list().map { LoginItemRules.AppRef(url: $0.url, name: $0.name, bundleID: $0.bundleID) }
    out("catalog: \(apps.count) apps in \(clock.now - catalogStart)")
    let itemsStart = clock.now
    let engine = LoginItemsEngine(environment: environment, policy: policy, tools: tools,
                                  disposal: DisposalEngine(policy: policy, ignoreStore: IgnoreListStore(url: AppPaths.ignoreList),
                                                           log: JSONLDeletionLog(directory: AppPaths.deletionLogDirectory), tools: tools),
                                  ignoreStore: IgnoreListStore(url: AppPaths.ignoreList), classic: ClassicLoginItemsService(),
                                  installedApps: { apps })
    let scan = await engine.scan()
    out("login items: \(scan.items.count) in \(clock.now - itemsStart); access \(scan.access.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue)=\($0.value)" }.joined(separator: " ")); classic \(scan.classicListAvailable)")
    for kind in LoginItemKind.allCases {
        let rows = scan.items(of: kind)
        out("  \(kind.rawValue): \(rows.count) (actionable \(rows.filter { !$0.availableActions.isEmpty }.count))")
        for item in rows {
            let actions = item.availableActions.map { $0.rawValue }.joined(separator: "/")
            out("     \(item.state.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0)) \(item.name) [\(item.label)]\(item.protection.map { " ⛔\($0.rawValue)" } ?? "")\(item.isPlaceholder ? " {}" : "")\(item.programExists == false ? " program missing" : "") \(actions.isEmpty ? "" : "→ " + actions)\(item.loadedFrom.map { " loaded from \($0)" } ?? "")")
        }
    }
case "catalog":
    // Markdown table of the catalog for docs/catalog.md.
    out("| id | group | roots | risk | disposal | smart select | preselect? | FDA |")
    out("| --- | --- | --- | --- | --- | --- | --- | --- |")
    for def in GlintJunkCatalog.catalog {
        let roots = def.roots.map { spec -> String in
            switch spec {
            case .children(let p, _): "`\(p)/*`"
            case .item(let p, _): "`\(p)`"
            case .glob(let p, _): "`\(p)`"
            case .mountedVolumeTrashes: "`/Volumes/*/.Trashes/<uid>/*`"
            case .tool(let t): "tool: \(t.rawValue)"
            case .electronCaches: "`~/Library/Application Support/<Electron 앱>/{Cache, Code Cache, GPUCache}`"
            }
        }.joined(separator: "<br>")
        let rules = def.smartSelect.map { "\($0)" }.joined(separator: ", ")
        let disposal: String = switch def.disposal { case .removePermanently: "영구 삭제"; case .moveToTrash: "휴지통"; case .tool: "도구" }
        out("| \(def.id)\(def.enabledByDefault ? "" : " (기본 꺼짐)") | \(def.group) | \(roots) | \(def.risk) | \(disposal) | \(rules) | \(def.smartSelect.contains(.never) || def.risk == .high ? "아니요" : "예") | \(def.requiresFullDiskAccess ? "필요" : "") |")
    }
case "purgeable":
    let recovery = PurgeableSpaceRecovery()
    let volume = "/"
    func capacities() -> String {
        guard let r = MaintenanceScanner.readPurgeable(volumePath: volume) else { return "capacities unreadable" }
        return "available \(r.available) B (\(bytes(r.available))), important \(r.availableImportant) B (\(bytes(r.availableImportant))), purgeable \(bytes(r.purgeable))"
    }
    let s = recovery.symbols
    out("symbols: estimate \(String(s.estimate, radix: 16)) start \(String(s.start, radix: 16)) cancel \(String(s.cancel, radix: 16)) purge \(String(s.purge, radix: 16)); available \(recovery.isAvailable)")
    out("before: \(capacities())")
    let estimateStart = clock.now
    let estimate = await recovery.estimate(volumePath: volume)
    out("estimate: \(estimate.map { "\($0) B (\(bytes($0)))" } ?? "unavailable") in \(clock.now - estimateStart)")
    switch args.dropFirst().first {
    case "estimate":
        break
    case "recover":
        guard args.count > 2, let requested = Int64(args[2]), requested > 0 else {
            out("usage: glint-dev purgeable recover <bytes> [--yes]")
            break
        }
        guard args.contains("--yes") else {
            out("dry run: would ask CSDiskSpaceStartRecovery to raise the available capacity of \(volume) by \(requested) B (\(bytes(requested))); add --yes to run it")
            break
        }
        let start = clock.now
        for await event in recovery.events(volumePath: volume, requestedBytes: requested) {
            switch event {
            case .started(let before, let target):
                out("started: available before \(before) B, target \(target) B")
            case .progress(let p):
                out("  progress \(p.recoveredBytes) B (\(bytes(p.recoveredBytes)))\(p.finished ? " finished" : "") at \(clock.now - start)")
            case .completed(let r):
                out("completed: reachedTarget \(r.reachedTarget), availableAfter \(r.availableAfter) B\(r.errorDescription.map { ", error \($0)" } ?? "") in \(clock.now - start)")
            case .failed(let reason):
                out("failed: \(reason)")
            }
        }
        out("after: \(capacities())")
    default:
        out("usage: glint-dev purgeable estimate | purgeable recover <bytes> [--yes]")
    }
default:
    out("usage: glint-dev junk [category…] | map [path] | clutter | apps | perf | catalog | purgeable estimate | purgeable recover <bytes> [--yes]")
}
