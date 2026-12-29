import GlintCore
import Foundation
import Testing
@testable import GlintFeatures

@Suite struct BetaThreeTests {
    @Test func releaseOrderingAndSafety() throws {
        let versions = ["v0.1.0-beta.2", "v0.1.0-beta.3", "v0.1.0-beta.10", "v0.1.0", "v0.2.0-beta.1", "v1.0.0"]
        let releases = versions.compactMap { GlintRelease(tag: $0) }
        #expect(releases.count == 6)
        #expect(releases.reversed().sorted() == releases)
        #expect(releases[1].label == "0.1.0 Beta 3")
        for bad in ["v0.1.0/../../x", "0.1.0", "v0.1.0-beta.-1", "v0.1.0-beta.0", "v01.1.0", "v0.1.0-beta.2?x"] {
            #expect(GlintRelease(tag: bad) == nil)
        }
        func row(_ beta: Int, draft: Bool = false, valid: Bool = true) -> String {
            let asset = valid ? "Glint-0.1.0-beta.\(beta)-arm64.zip" : "strange.zip"
            return #"{"tag_name":"v0.1.0-beta.\#(beta)","draft":\#(draft),"prerelease":true,"assets":[{"name":"\#(asset)","size":3,"state":"uploaded"}]}"#
        }
        let json = "[" + [row(2), row(11, draft: true), row(10), row(14, valid: false), row(1)].joined(separator: ",") + "]"
        let best = try GlintRelease.newest(in: Data(json.utf8))
        #expect(best == releases[2])
        #expect(best.url.absoluteString == "https://github.com/jaewoo4200/Glint/releases/tag/v0.1.0-beta.10")
        #expect(throws: (any Error).self) { try GlintRelease.newest(in: Data("[]".utf8)) }
    }

    @Test func dailyOptInWelcomeDismissAndRetry() async throws {
        let name = "GlintTest." + UUID().uuidString
        let d = try #require(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        let newer = try #require(GlintRelease(tag: "v0.1.0-beta.4"))
        let first = ReleaseStore(defaults: d, enabled: true) { newer }
        #expect(first.showGuide && !first.automatic)
        first.finishGuide()
        await first.check()
        #expect(first.state == .idle)
        first.automatic = true
        let now = Date()
        await first.check(now: now)
        #expect(first.banner == newer)
        first.dismiss()
        let next = ReleaseStore(defaults: d, enabled: true) { throw URLError(.timedOut) }
        #expect(!next.showGuide && next.banner == nil && next.state == .available(newer))
        await next.check(now: now.addingTimeInterval(86399))
        #expect(next.state == .available(newer))
        await next.check(now: now.addingTimeInterval(86400))
        #expect(next.state == .failed)
        let retry = ReleaseStore(defaults: d, enabled: true) { .current }
        await retry.check(manual: true)
        #expect(retry.state == .current && retry.banner == nil)
    }

    @Test func languageAndSpaceReadings() {
        #expect(GlintLanguage.useEnglish(nil, preferred: ["en-US", "ko"]))
        #expect(!GlintLanguage.useEnglish("ko", preferred: ["en-US"]))
        #expect(GlintLanguage.useEnglish("en", preferred: ["ko-KR"]))
        #expect(!GlintLanguage.useEnglish("system", preferred: ["ko-KR", "en"]))
        #expect(SpaceReading.delta(before: 100, after: 110) == 10)
        #expect(SpaceReading.delta(before: 100, after: 90) == -10)
        #expect(SpaceReading.delta(before: 100, after: 100) == 0)
        #expect(SpaceReading.delta(before: 100, after: nil) == nil)
        #expect(SpaceReading.delta(before: nil, after: 110) == nil)
        #expect(SpaceReading.summary(before: 100, after: 90).contains("−"))
        #expect(SpaceReading.trash(1024).contains("휴지통"))
    }
}
