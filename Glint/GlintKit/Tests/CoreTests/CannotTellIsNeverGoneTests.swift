import Foundation
@testable import GlintCore
import Testing

/// A check that cannot answer never reads as the permissive answer: a Spotlight query that could not run is not
/// "not installed" (so never "broken" or a leftover), and an iCloud status that could not be read is not "local".
@Suite struct CannotTellIsNeverGoneTests {
    private struct ProviderError: Error {}

    @Test func aSpotlightQueryThatCouldNotRunIsUnknownNeverNotInstalled() {
        #expect(AppLookupService.location(fromSpotlight: nil) == .unknown)
        #expect(AppLookupService.location(fromSpotlight: true) == .unknown)
        #expect(AppLookupService.location(fromSpotlight: false) == .notInstalled)
    }

    @Test func aSpotlightQueryThatCouldNotRunKeepsTheAppCountedAsPresent() {
        #expect(AppLookupService.existence(fromSpotlight: nil))
        #expect(AppLookupService.existence(fromSpotlight: true))
        #expect(!AppLookupService.existence(fromSpotlight: false))
    }

    @Test func anUnreadableICloudStatusIsRefusedAsSynced() {
        #expect(SafetyPolicy.ubiquityRefusal(path: "/x", read: { throw ProviderError() }) == .cloudSynced)
        #expect(SafetyPolicy.ubiquityRefusal(path: "/x", read: { true }) == .cloudSynced)
        #expect(SafetyPolicy.ubiquityRefusal(path: "/x", read: { false }) == nil)
        #expect(SafetyPolicy.ubiquityRefusal(path: "/x", read: { nil }) == nil)
    }
}
