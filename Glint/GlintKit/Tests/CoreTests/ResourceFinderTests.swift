import Foundation
@testable import GlintCore
import Testing

/// A fixture home with two vendor apps and the Library files the rules must sort between them.
struct LibraryFixture {
    let fx: Fixture
    let alpha: InstalledApp
    let beta: InstalledApp
    let policy: SafetyPolicy
    let indexer: LibraryIndexer

    init() throws {
        fx = try Fixture()
        let home = fx.root.appending(path: "home")
        alpha = ResourceMatchingTests.app(home.appending(path: "Applications/Alpha.app").path(percentEncoded: false),
                                          id: "com.example.alpha", name: "Alpha", vendor: "Example Inc.", team: "TEAM123456",
                                          groups: ["TEAM123456.group.com.example.shared"], embedded: ["com.example.alpha.helper"])
        beta = ResourceMatchingTests.app(home.appending(path: "Applications/Beta.app").path(percentEncoded: false),
                                         id: "com.example.alpha.beta", name: "Beta", vendor: "Example Inc.", team: "TEAM123456",
                                         groups: ["TEAM123456.group.com.example.shared"])
        try fx.file("home/Applications/Alpha.app/Contents/MacOS/Alpha", bytes: 100)
        try fx.file("home/Applications/Beta.app/Contents/MacOS/Beta", bytes: 100)
        try fx.file("home/Library/Caches/com.example.alpha/a.bin", bytes: 4096)
        try fx.file("home/Library/Caches/com.example.alpha.beta/b.bin", bytes: 4096)
        try fx.file("home/Library/Caches/com.example.alphabet/c.bin", bytes: 4096)
        try fx.file("home/Library/Caches/com.example.alpha.helper/h.bin", bytes: 4096)
        try fx.file("home/Library/Caches/com.example.alpha.cache2/d.bin", bytes: 4096)
        try fx.file("home/Library/Caches/com.example.other/e.bin", bytes: 4096)
        try fx.file("home/Library/Preferences/com.example.alpha.plist", bytes: 100)
        try fx.file("home/Library/Preferences/ByHost/com.example.alpha.0A1B2C3D.plist", bytes: 100)
        try fx.file("home/Library/Application Support/Alpha/data.db", bytes: 8192)
        try fx.file("home/Library/Application Support/Example/Alpha/x", bytes: 100)
        try fx.file("home/Library/Application Support/Example/Gamma/x", bytes: 100)
        try fx.file("home/Library/Logs/DiagnosticReports/Alpha-2026-10-01-101010.ips", bytes: 100)
        try fx.file("home/Library/Logs/DiagnosticReports/Alphabet-2026-10-01-101010.ips", bytes: 100)
        try fx.file("home/Library/Group Containers/TEAM123456.group.com.example.shared/s", bytes: 100)
        try fx.file("home/Library/Group Containers/TEAM123456.other/s", bytes: 100)
        try fx.file("home/Library/Containers/com.example.alpha/Data/x", bytes: 100)
        try fx.file("home/Library/HTTPStorages/com.example.alpha.binarycookies", bytes: 100)
        try fx.file("home/.alpha", bytes: 10)
        try fx.file("home/.config/alpha/settings", bytes: 10)
        try Self.plist(fx, "home/Library/LaunchAgents/com.example.alpha.agent.plist",
                       ["Label": "com.example.alpha.agent", "Program": alpha.url.appending(path: "Contents/MacOS/Alpha").path(percentEncoded: false)])
        try Self.plist(fx, "home/Library/LaunchAgents/com.other.thing.plist",
                       ["Label": "com.other.thing", "ProgramArguments": ["/usr/bin/true"], "AssociatedBundleIdentifiers": ["com.example.alpha"]])
        try Self.plist(fx, "home/Library/LaunchAgents/com.unrelated.job.plist", ["Label": "com.unrelated.job", "ProgramArguments": ["/usr/bin/true"]])
        policy = SafetyPolicy(environment: fx.environment())
        indexer = LibraryIndexer(environment: fx.environment(), includeReceipts: false)
    }

    static func plist(_ fx: Fixture, _ relative: String, _ dict: [String: Any]) throws {
        let url = fx.root.appending(path: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0).write(to: url)
    }

    func finder(ignore: IgnoreMatcher = .empty(), appExists: @escaping @Sendable (BundleID) async -> Bool = { _ in false },
                lastSeen: [BundleID: Date] = [:]) -> ResourceFinder {
        ResourceFinder(policy: policy, environment: fx.environment(), indexer: indexer, fullDiskAccess: { .granted },
                       appExists: appExists, lastSeen: { lastSeen })
    }

    func path(_ relative: String) -> String { fx.canonicalRoot + "/" + relative }
}

@Suite struct ResourceFinderTests {
    @Test func classifiesAlphaResourcesByRule() async throws {
        let lib = try LibraryFixture()
        let finder = lib.finder()
        let index = try await finder.buildIndex()
        let resources = await finder.resources(for: lib.alpha, in: index, catalog: [lib.alpha, lib.beta], ignore: .empty())
        let byPath = Dictionary(uniqueKeysWithValues: resources.map { ($0.id, $0) })
        func rule(_ relative: String) -> MatchRule? { byPath[lib.path(relative)]?.evidence.first?.rule }

        #expect(resources.first?.kind == .bundle && resources.first?.score == 100)
        #expect(rule("home/Library/Caches/com.example.alpha") == .exactBundleID)
        #expect(byPath[lib.path("home/Library/Caches/com.example.alpha")]?.kind == .caches)
        #expect(byPath[lib.path("home/Library/Caches/com.example.alpha.beta")] == nil)        // Beta's, longest id wins
        #expect(rule("home/Library/Caches/com.example.alphabet") == .vendorPrefix)              // no dot boundary
        #expect(byPath[lib.path("home/Library/Caches/com.example.alphabet")]?.sharedWith == ["com.example.alpha.beta"])
        #expect(rule("home/Library/Caches/com.example.alpha.helper") == .embeddedBundleID)
        #expect(rule("home/Library/Caches/com.example.alpha.cache2") == .childOfBundleID)
        #expect(rule("home/Library/Caches/com.example.other") == .vendorPrefix)
        #expect(rule("home/Library/Preferences/com.example.alpha.plist") == .exactBundleID)
        #expect(byPath[lib.path("home/Library/Preferences/com.example.alpha.plist")]?.kind == .preferences)
        #expect(rule("home/Library/Preferences/ByHost/com.example.alpha.0A1B2C3D.plist") == .childOfBundleID)
        #expect(rule("home/Library/Application Support/Alpha") == .appNameFolder)
        #expect(rule("home/Library/Application Support/Example/Alpha") == .vendorFolderAppName)
        #expect(byPath[lib.path("home/Library/Application Support/Example")] == nil)            // a child matched: not the vendor folder
        #expect(byPath[lib.path("home/Library/Application Support/Example/Gamma")] == nil)
        #expect(rule("home/Library/Logs/DiagnosticReports/Alpha-2026-10-01-101010.ips") == .appNameFolder)
        #expect(byPath[lib.path("home/Library/Logs/DiagnosticReports/Alpha-2026-10-01-101010.ips")]?.kind == .crashReport)
        #expect(byPath[lib.path("home/Library/Logs/DiagnosticReports/Alphabet-2026-10-01-101010.ips")] == nil)
        #expect(rule("home/Library/Group Containers/TEAM123456.group.com.example.shared") == .appGroupSharedClaimants)
        #expect(byPath[lib.path("home/Library/Group Containers/TEAM123456.group.com.example.shared")]?.sharedWith == ["com.example.alpha.beta"])
        #expect(rule("home/Library/Group Containers/TEAM123456.other") == .teamPrefixShared)
        #expect(rule("home/Library/Containers/com.example.alpha") == .exactBundleID)
        #expect(byPath[lib.path("home/Library/Containers/com.example.alpha")]?.kind == .container)
        #expect(rule("home/Library/HTTPStorages/com.example.alpha.binarycookies") == .exactBundleID)
        #expect(rule("home/.alpha") == .sharedOrWeakName)
        #expect(byPath[lib.path("home/.alpha")]?.kind == .dotfile)
        #expect(rule("home/.config/alpha") == .sharedOrWeakName)
        #expect(rule("home/Library/LaunchAgents/com.example.alpha.agent.plist") == .launchdProgramInsideBundle)
        #expect(byPath[lib.path("home/Library/LaunchAgents/com.example.alpha.agent.plist")]?.kind == .launchAgent)
        #expect(rule("home/Library/LaunchAgents/com.other.thing.plist") == .associatedBundleIdentifiers)
        #expect(byPath[lib.path("home/Library/LaunchAgents/com.unrelated.job.plist")] == nil)

        // Preselection: strong, unshared rules only; leftovers mode adds the regenerable requirement.
        let preselected = Set(resources.filter { $0.isPreselected(mode: .uninstall) }.map { ($0.id as NSString).lastPathComponent })
        #expect(preselected.contains("com.example.alpha") && preselected.contains("Alpha") && preselected.contains("com.example.alpha.agent.plist"))
        #expect(!preselected.contains("com.example.alphabet") && !preselected.contains(".alpha") && !preselected.contains("TEAM123456.other"))
        let leftoverMode = resources.filter { $0.isPreselected(mode: .leftovers) }.map(\.kind)
        #expect(!leftoverMode.contains(.container) && !leftoverMode.contains(.preferences) && leftoverMode.contains(.caches))
    }

    @Test func betaOwnsItsOwnChildrenAndNothingOfAlpha() async throws {
        let lib = try LibraryFixture()
        let finder = lib.finder()
        let index = try await finder.buildIndex()
        let resources = await finder.resources(for: lib.beta, in: index, catalog: [lib.alpha, lib.beta], ignore: .empty())
        let names = Set(resources.map { ($0.id as NSString).lastPathComponent })
        #expect(names.contains("com.example.alpha.beta"))
        #expect(!names.contains("com.example.alpha") && !names.contains("Alpha") && !names.contains("com.example.alpha.cache2"))
        #expect(names.contains("com.example.alphabet"))   // vendor sibling, weak, shared with Alpha
        #expect(resources.first { $0.id.hasSuffix("com.example.alphabet") }?.sharedWith == ["com.example.alpha"])
    }

    @Test func ignoredPathsAndBundleIDsAreDroppedAndContainedOnesMarked() async throws {
        let lib = try LibraryFixture()
        let rules = [IgnoreRule(addedFrom: .applications, target: .path(lib.path("home/Library/Caches/com.example.alpha.cache2"))),
                     IgnoreRule(addedFrom: .applications, target: .bundleID("com.example.alpha.helper")),
                     IgnoreRule(addedFrom: .applications, target: .path(lib.path("home/Library/Application Support/Alpha/data.db")))]
        let ignore = IgnoreMatcher(rules: rules, loadedAt: Date())
        let finder = lib.finder(ignore: ignore)
        let index = try await finder.buildIndex()
        let resources = await finder.resources(for: lib.alpha, in: index, catalog: [lib.alpha, lib.beta], ignore: ignore)
        let byPath = Dictionary(uniqueKeysWithValues: resources.map { ($0.id, $0) })
        #expect(byPath[lib.path("home/Library/Caches/com.example.alpha.cache2")] == nil)
        #expect(byPath[lib.path("home/Library/Caches/com.example.alpha.helper")] == nil)
        let support = try #require(byPath[lib.path("home/Library/Application Support/Alpha")])
        // The matcher reports the folded (lower-cased) path of the ignored descendant.
        #expect(support.refusal == .containsIgnored(lib.path("home/Library/Application Support/Alpha/data.db").lowercased()))
        #expect(!support.isPreselected(mode: .uninstall))
    }

    @Test func systemAppsYieldOnlyTheirRefusedBundle() async throws {
        let lib = try LibraryFixture()
        var calculator = ResourceMatchingTests.app("/System/Applications/Calculator.app", id: "com.apple.calculator", name: "Calculator")
        calculator.removability = .system
        try lib.fx.file("home/Library/Caches/com.apple.calculator/x", bytes: 10)
        let finder = lib.finder()
        let index = try await finder.buildIndex()
        let resources = await finder.resources(for: calculator, in: index, catalog: [calculator, lib.alpha], ignore: .empty())
        #expect(resources.count == 1 && resources[0].kind == .bundle && resources[0].refusal == .systemApp)
    }

    @Test func consentGatedLocationsAreListedByNameWithoutFullDiskAccess() async throws {
        let lib = try LibraryFixture()
        let finder = ResourceFinder(policy: lib.policy, environment: lib.fx.environment(), indexer: lib.indexer, fullDiskAccess: { .denied })
        let index = try await finder.buildIndex()
        #expect(index.access[.containers] == .tccDenied && index.access[.caches] == .readable)
        let resources = await finder.resources(for: lib.alpha, in: index, catalog: [lib.alpha], ignore: .empty())
        let container = try #require(resources.first { $0.kind == .container })
        #expect(container.tccProtected && !container.isPreselected(mode: .uninstall))
        var seen: [LocationKey: ByteCount] = [:]
        for await update in finder.sizes(of: resources) { seen[update.resourceID] = update.bytes }
        #expect(seen[container.id] == nil)                                   // never opened
        #expect(seen[lib.path("home/Library/Caches/com.example.alpha")] == 4096)
    }

    @Test func sizesLandForEveryOpenableResource() async throws {
        let lib = try LibraryFixture()
        let finder = lib.finder()
        let index = try await finder.buildIndex()
        let resources = await finder.resources(for: lib.alpha, in: index, catalog: [lib.alpha, lib.beta], ignore: .empty())
        var sizes: [LocationKey: ByteCount] = [:]
        for await update in finder.sizes(of: resources) { sizes[update.resourceID] = update.bytes }
        #expect(sizes.count == resources.count)
        #expect(sizes[lib.path("home/Library/Application Support/Alpha")] == 8192)
    }
}
