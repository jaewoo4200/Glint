import Darwin
import Foundation
import GlintCore
import Testing

/// Broken preferences / launch agents and the "unchanged since creation" rule, through the scanner.
@Suite struct BrokenItemTests {
    static let catalog: [JunkCategoryDefinition] = [
        .init(id: "brokenPrefs", group: "userJunk",
              roots: [.children(of: "~/Library/Preferences", requiresFullDiskAccess: false)],
              risk: .medium, disposal: .moveToTrash, smartSelect: [.brokenAndOlderThan(days: 0)],
              hidden: [.suffix(".lockfile")], brokenCheck: .preferencesPlist),
        .init(id: "brokenAgents", group: "userJunk",
              roots: [.children(of: "~/Library/LaunchAgents", requiresFullDiskAccess: false)],
              risk: .medium, disposal: .moveToTrash, smartSelect: [.brokenAndOlderThan(days: 0)], brokenCheck: .launchdJob),
        .init(id: "attachments", group: "appData",
              roots: [.children(of: "~/Mail Downloads", requiresFullDiskAccess: false)],
              risk: .medium, disposal: .moveToTrash, smartSelect: [.unmodifiedSinceCreation]),
    ]

    static func plist(_ fx: Fixture, _ relative: String, _ dict: [String: Any]) throws {
        let url = fx.root.appending(path: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0).write(to: url)
    }

    static func scan(_ fx: Fixture, _ category: String) async -> JunkCategoryResult? {
        let policy = SafetyPolicy(environment: fx.environment(), catalog: RootCatalog(junkRoots: catalog.rootCatalog))
        let scanner = JunkScanner(catalog: catalog, policy: policy)
        var out: JunkCategoryResult?
        for await event in scanner.scan(JunkScanRequest(categories: [category], ignore: .empty(), fullDiskAccess: .unknown)) {
            if case .categoryFinished(let r) = event { out = r }
        }
        return out
    }

    @Test func onlyUnparseablePreferencesAreBroken() async throws {
        let fx = try Fixture()
        try Self.plist(fx, "home/Library/Preferences/com.example.fine.plist", ["a": 1])
        try fx.file("home/Library/Preferences/com.example.broken.plist", bytes: 64, fill: 0x7B)   // "{{{{": not a plist
        try fx.file("home/Library/Preferences/com.example.empty.plist", bytes: 0)
        try fx.file("home/Library/Preferences/com.example.broken.plist.lockfile", bytes: 8)
        let result = try #require(await Self.scan(fx, "brokenPrefs"))
        let byName = Dictionary(uniqueKeysWithValues: result.items.map { ($0.displayName, $0) })
        #expect(byName["com.example.broken.plist"]?.isSmartSelected == true)
        #expect(byName["com.example.fine.plist"]?.isSmartSelected == false && byName["com.example.fine.plist"]?.uncheckedReason == .notBroken)
        #expect(byName["com.example.empty.plist"]?.isSmartSelected == false)
        #expect(byName["com.example.broken.plist.lockfile"] == nil)   // hidden
        #expect(BrokenItemClassifier.isBroken(path: fx.root.appending(path: "home/Library/Preferences/com.example.broken.plist").path(percentEncoded: false), check: .preferencesPlist))
    }

    @Test func launchAgentsAreBrokenOnlyWhenTheirProgramIsGone() async throws {
        let fx = try Fixture()
        try Self.plist(fx, "home/Library/LaunchAgents/com.gone.agent.plist", ["Label": "com.gone.agent", "Program": fx.root.appending(path: "nowhere/agent").path(percentEncoded: false)])
        try Self.plist(fx, "home/Library/LaunchAgents/com.alive.agent.plist", ["Label": "com.alive.agent", "ProgramArguments": ["/usr/bin/true"]])
        try Self.plist(fx, "home/Library/LaunchAgents/com.bundle.agent.plist", ["Label": "com.bundle.agent", "BundleProgram": "Contents/MacOS/x"])
        try Self.plist(fx, "home/Library/LaunchAgents/com.nokey.agent.plist", ["Label": "com.nokey.agent"])
        try Self.plist(fx, "home/Library/LaunchAgents/com.volume.agent.plist", ["Label": "com.volume.agent", "Program": "/Volumes/Gone/agent"])
        let result = try #require(await Self.scan(fx, "brokenAgents"))
        let selected = Set(result.items.filter(\.isSmartSelected).map(\.displayName))
        #expect(selected == ["com.gone.agent.plist"])
        #expect(result.items.filter { !$0.isSmartSelected }.allSatisfy { $0.uncheckedReason == .notBroken })
    }

    @Test func attachmentsEditedAfterSavingAreNotPreselected() async throws {
        let fx = try Fixture()
        try fx.file("home/Mail Downloads/untouched.pdf", bytes: 100)
        let edited = try fx.file("home/Mail Downloads/edited.pdf", bytes: 100)
        // Touch the mtime 10 minutes into the future: birth and modification now differ by far more than 2 s.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(600)], ofItemAtPath: edited.path(percentEncoded: false))
        let result = try #require(await Self.scan(fx, "attachments"))
        let byName = Dictionary(uniqueKeysWithValues: result.items.map { ($0.displayName, $0) })
        #expect(byName["untouched.pdf"]?.isSmartSelected == true)
        #expect(byName["edited.pdf"]?.isSmartSelected == false && byName["edited.pdf"]?.uncheckedReason == .userData)
    }

    @Test func attachmentFoldersEditedInsideAreNotPreselected() async throws {
        // Mail keeps each attachment in its own folder: the folder's own timestamps never change when the file is edited.
        let fx = try Fixture()
        try fx.file("home/Mail Downloads/8F1C-untouched/report.pdf", bytes: 100)
        let edited = try fx.file("home/Mail Downloads/2B7D-edited/contract.pdf", bytes: 100)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(600)], ofItemAtPath: edited.path(percentEncoded: false))
        let result = try #require(await Self.scan(fx, "attachments"))
        let byName = Dictionary(uniqueKeysWithValues: result.items.map { ($0.displayName, $0) })
        #expect(byName["8F1C-untouched"]?.isSmartSelected == true)
        #expect(byName["2B7D-edited"]?.isSmartSelected == false && byName["2B7D-edited"]?.uncheckedReason == .userData)
    }
}
