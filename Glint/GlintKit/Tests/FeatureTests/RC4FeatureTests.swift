import Foundation
import Testing
@testable import GlintFeatures

@MainActor struct RC4FeatureTests {
    @Test func monthAndAllTimeAreSignedAndIndependent() throws {
        var ledger = SpaceLedger()
        let cal = Calendar(identifier: .gregorian)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        ledger.record(before: 50, after: 100, at: date, calendar: cal)
        ledger.record(before: 120, after: 100, at: date, calendar: cal)
        #expect(ledger.monthly == 30 && ledger.total == 30)
        ledger.record(before: 40, after: 10, at: date.addingTimeInterval(35 * 86400), calendar: cal)
        #expect(ledger.monthly == -30 && ledger.total == 0)
        #expect(try JSONDecoder().decode(SpaceLedger.self, from: JSONEncoder().encode(ledger)) == ledger)
    }

    @Test func stableUpdatesOutrankRC4() throws {
        let stable = try #require(GlintRelease(tag: "v0.1.0"))
        let rc = try #require(GlintRelease(tag: "v0.1.0-rc.4"))
        #expect(stable > rc && !stable.isPrerelease && rc.isPrerelease)
        #expect(rc > (try #require(GlintRelease(tag: "v0.1.0-rc.3"))))
    }
}
