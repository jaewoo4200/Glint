import Foundation
import Testing
@testable import GlintFeatures

@Suite struct ReleaseCandidateTests {
    @Test func candidateOrderAndIdentity() throws {
        let tags = ["v0.1.0-beta.999", "v0.1.0-rc.1", "v0.1.0-rc.2", "v0.1.0-rc.10", "v0.1.0", "v0.1.1-beta.1"]
        let releases = try tags.map { try #require(GlintRelease(tag: $0)) }
        #expect(releases.reversed().sorted() == releases)
        #expect(releases[1].label == "0.1.0 RC 1")
        #expect(releases[1].url.absoluteString == "https://github.com/jaewoo4200/Glint/releases/tag/v0.1.0-rc.1")
        for invalid in ["rc.0", "RC.1", "rc.01", "rc.-1", "rc.1-beta.4", "rc.1/../", "rc.9999999999999999999999999"] {
            #expect(GlintRelease(tag: "v0.1.0-" + invalid) == nil)
        }
    }

    @Test func updateChannelAndPackageMustMatch() throws {
        let rows = Data("""
        [
        {"tag_name":"v0.0.9","draft":false,"prerelease":false,"assets":[{"name":"Glint-0.0.9-arm64.zip","state":"uploaded","size":1}]},
        {"tag_name":"v0.1.0-rc.2","draft":false,"prerelease":true,"assets":[{"name":"Glint-0.1.0-rc.2-arm64.zip","state":"uploaded","size":1}]},
        {"tag_name":"v0.1.0-rc.3","draft":false,"prerelease":false,"assets":[{"name":"Glint-0.1.0-rc.3-arm64.zip","state":"uploaded","size":1}]},
        {"tag_name":"v0.1.0-rc.4","draft":false,"prerelease":true,"assets":[{"name":"Glint-0.1.0-rc.2-arm64.zip","state":"uploaded","size":1}]},
        {"tag_name":"v0.1.0-rc.5","draft":true,"prerelease":true,"assets":[{"name":"Glint-0.1.0-rc.5-arm64.zip","state":"uploaded","size":1}]}
        ]
        """.utf8)
        #expect(try GlintRelease.newest(in: rows, includeBeta: true).label == "0.1.0 RC 2")
        #expect(try GlintRelease.newest(in: rows, includeBeta: false).label == "0.0.9")
    }

    @Test func stableOnlyWithPreviewFeed() async throws {
        let rows = Data("""
        [{"tag_name":"v0.1.0-beta.4","draft":false,"prerelease":true,"assets":[{"name":"Glint-0.1.0-beta.4-arm64.zip","state":"uploaded","size":1}]}]
        """.utf8)
        let d = TestDefaults.suite("stable")
        let store = ReleaseStore(defaults: d, enabled: true) {
            try GlintRelease.newest(in: rows, includeBeta: false)
        }
        store.includeBeta = false
        await store.check(manual: true)
        #expect(store.state == .noStableRelease && store.checkedAt != nil && store.banner == nil)
    }

    @Test func betaFourPreferencesAndChannelCache() async throws {
        let d = TestDefaults.suite("rc1")
        d.set(true, forKey: "welcome.seen")
        d.set(true, forKey: "updates.automatic")
        d.set(false, forKey: "updates.beta.preview")
        d.set("v0.1.0-rc.2", forKey: "updates.found")
        let rc = try #require(GlintRelease(tag: "v0.1.0-rc.2"))
        let store = ReleaseStore(defaults: d, enabled: true) { rc }
        #expect(store.automatic && !store.showGuide && !store.includeBeta)
        #expect(store.banner == nil && store.state == .idle)
        store.includeBeta = true
        await store.check(manual: true)
        #expect(store.banner == rc && store.state == .available(rc))
        store.dismiss()
        let reopened = ReleaseStore(defaults: d, enabled: true)
        #expect(reopened.banner == nil && reopened.state == .available(rc))
    }
}
