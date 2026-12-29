import Foundation
@testable import GlintCore
import Testing

/// BundleProgram is relative to the owning bundle: the indexer finds that bundle (plist location, then
/// AssociatedBundleIdentifiers through the app locator) and only calls a job missing when no associated app exists.
@Suite struct BundleProgramTests {
    static let agentPlist = "home/Library/LaunchAgents/com.vendor.agent.plist"

    static func plantAgent(_ fx: Fixture, associated: Any? = "com.vendor.app", bundleProgram: String = "Contents/MacOS/agent",
                           at path: String = agentPlist) throws {
        var plist: [String: Any] = ["Label": "com.vendor.agent", "BundleProgram": bundleProgram]
        if let associated { plist["AssociatedBundleIdentifiers"] = associated }
        try LibraryFixture.plist(fx, path, plist)
    }

    static func index(_ fx: Fixture, locator: AppLocator?) async -> LibraryIndex {
        await LibraryIndexer(environment: fx.environment(), includeReceipts: false, appLocator: locator)
            .build(fullDiskAccess: .granted)
    }

    static func job(_ index: LibraryIndex) throws -> LaunchdJob {
        try #require(index.launchdJobs.first { $0.label == "com.vendor.agent" })
    }

    @Test func anInstalledAppWithTheProgramIsPresent() async throws {
        let fx = try Fixture()
        try Self.plantAgent(fx)
        let app = try fx.dir("Apps/Vendor.app")
        try fx.file("Apps/Vendor.app/Contents/MacOS/agent")

        let job = try Self.job(await Self.index(fx) { _ in .installed([app]) })

        #expect(job.bundleProgram == "Contents/MacOS/agent")
        #expect(job.programExists == true)
    }

    @Test func anInstalledAppWithoutTheProgramIsUnknownNeverBroken() async throws {
        let fx = try Fixture()
        try Self.plantAgent(fx)
        let app = try fx.dir("Apps/Vendor.app")

        let job = try Self.job(await Self.index(fx) { _ in .installed([app]) })

        #expect(job.programExists == nil)
    }

    @Test func onlyWhenEveryAssociatedAppIsGoneIsTheProgramMissing() async throws {
        let fx = try Fixture()
        try Self.plantAgent(fx, associated: ["com.vendor.app", "com.vendor.app2"])

        let gone = try Self.job(await Self.index(fx) { _ in .notInstalled })
        let mixed = try Self.job(await Self.index(fx) { id in id == "com.vendor.app" ? .notInstalled : .unknown })

        #expect(gone.programExists == false)
        #expect(mixed.programExists == nil)
    }

    @Test func noLocatorOrNoAssociatedIdentifierLeavesItUnknown() async throws {
        let fx = try Fixture()
        try Self.plantAgent(fx)
        let withoutLocator = try Self.job(await Self.index(fx, locator: nil))
        let fx2 = try Fixture()
        try Self.plantAgent(fx2, associated: nil)
        let withoutIDs = try Self.job(await Self.index(fx2) { _ in .notInstalled })

        #expect(withoutLocator.programExists == nil)
        #expect(withoutIDs.programExists == nil)
    }

    @Test func aLocatorThatCannotTellForEveryIdentifierLeavesItUnknown() async throws {
        let fx = try Fixture()
        try Self.plantAgent(fx, associated: ["com.vendor.app", "com.vendor.app2"])

        let job = try Self.job(await Self.index(fx) { _ in .unknown })

        #expect(job.programExists == nil)
    }

    @Test func aProgramPathThatClimbsOutOfTheBundleIsUnknown() async throws {
        let fx = try Fixture()
        try Self.plantAgent(fx, bundleProgram: "../../../usr/bin/true")
        let app = try fx.dir("Apps/Vendor.app")

        let climbing = try Self.job(await Self.index(fx) { _ in .installed([app]) })

        #expect(climbing.programExists == nil)
    }

    @Test func aPlistInsideAnAppBundleResolvesAgainstThatBundle() throws {
        let fx = try Fixture()
        let plistPath = "Apps/Vendor.app/Contents/Library/LaunchAgents/com.vendor.agent.plist"
        try Self.plantAgent(fx, associated: nil, at: plistPath)
        try fx.file("Apps/Vendor.app/Contents/MacOS/agent")
        let url = fx.root.appending(path: plistPath)

        let job = LibraryIndexer.launchdJob(plistURL: url, domain: .gui(uid: getuid()))

        #expect(BundleProgramResolver.owningBundle(ofPlist: url)?.lastPathComponent == "Vendor.app")
        #expect(job.programExists == true)
    }

    @Test func theBrokenAgentClassifierStillNeverCallsABundleProgramBroken() throws {
        let fx = try Fixture()
        try Self.plantAgent(fx)

        #expect(!BrokenItemClassifier.isBroken(path: fx.root.appending(path: Self.agentPlist).path(percentEncoded: false),
                                               check: .launchdJob))
    }
}
