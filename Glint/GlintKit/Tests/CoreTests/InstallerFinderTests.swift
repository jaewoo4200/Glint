import Foundation
import GlintCore
import Testing

@Suite struct InstallerFinderTests {
    @Test func findsImagesAndPackagesInDownloadsAndDesktop() async throws {
        let fx = try Fixture()
        try fx.file("home/Downloads/Google Chrome 118.dmg", bytes: 200_000)
        try fx.file("home/Downloads/Archive/old-installer.pkg", bytes: 50_000)
        try fx.file("home/Downloads/mounted.dmg", bytes: 10_000)
        try fx.file("home/Downloads/notes.txt", bytes: 100)
        try fx.file("home/Downloads/Some.app/Contents/Resources/inner.dmg", bytes: 10_000)   // inside a package: skipped
        try fx.file("home/Desktop/tool.zip", bytes: 30_000)
        try fx.symlink("home/Downloads/link.dmg", to: "mounted.dmg")
        let policy = SafetyPolicy(environment: fx.environment())
        let mountedPath = fx.canonicalRoot + "/home/Downloads/mounted.dmg"
        let finder = InstallerFinder(policy: policy, attachedImagePaths: { [mountedPath] },
                                     appNames: { ["Google Chrome", "Slack", "Zip"] })
        let files = await finder.installers(in: [.downloads, .desktop], ignore: .empty())
        let names = files.map { $0.url.lastPathComponent }
        #expect(names == ["Google Chrome 118.dmg", "old-installer.pkg", "tool.zip", "mounted.dmg"])   // by size
        let chrome = try #require(files.first { $0.kind == .dmg && $0.matchingAppName != nil })
        #expect(chrome.matchingAppName == "Google Chrome" && chrome.candidate != nil && chrome.refusal == nil)
        #expect(chrome.candidate?.origin == .installer(.dmg) && chrome.candidate?.preferredDisposal == .moveToTrash)
        let mounted = try #require(files.first { $0.url.lastPathComponent == "mounted.dmg" })
        #expect(mounted.isMounted && mounted.candidate == nil && mounted.refusal == .busy)
        #expect(files.first { $0.url.lastPathComponent == "tool.zip" }?.matchingAppName == nil)   // "Zip" is too short
        #expect(files.first { $0.url.lastPathComponent == "old-installer.pkg" }?.kind == .pkg)
    }

    @Test func ignoredInstallersAreDropped() async throws {
        let fx = try Fixture()
        try fx.file("home/Downloads/keep.dmg", bytes: 1000)
        let policy = SafetyPolicy(environment: fx.environment())
        let rule = IgnoreRule(addedFrom: .applications, target: .path(fx.canonicalRoot + "/home/Downloads/keep.dmg"))
        let files = await InstallerFinder(policy: policy).installers(in: [.downloads], ignore: IgnoreMatcher(rules: [rule], loadedAt: Date()))
        #expect(files.isEmpty)
    }
}
