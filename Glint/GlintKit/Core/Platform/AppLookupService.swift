// GlintCore platform · AppLookupService: "does any app with this bundle id still exist?" through LaunchServices and
// a Spotlight query over local volumes. Used by the leftover finder so an app run from a disk image, a DerivedData
// build or an app on another volume keeps its files from being called leftovers.
import AppKit
import CoreServices
import Foundation

public enum AppLookupService {
    public static func appExists(bundleID: BundleID) async -> Bool {
        let known = await MainActor.run { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil }
        if known { return true }
        return existence(fromSpotlight: spotlightKnows(bundleID: bundleID))
    }

    /// Where the apps with this bundle identifier are (BundleProgram resolution): LaunchServices first; when it knows
    /// none, Spotlight decides between "not installed" and "cannot tell" (an app Spotlight sees but LaunchServices
    /// has not registered is never called missing, and neither is one Spotlight could not be asked about).
    public static func locate(bundleID: BundleID) async -> AppLocation {
        guard ResourceMatching.isReverseDNS(bundleID.lowercased()) else { return .unknown }
        let urls = await MainActor.run { NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID) }
        if !urls.isEmpty { return .installed(urls) }
        return location(fromSpotlight: spotlightKnows(bundleID: bundleID))
    }

    /// LaunchServices knows no such app; what Spotlight answered decides: only a query that ran and found nothing is
    /// "not installed". A query that could not run (nil) cannot tell, and one that found the app cannot place it.
    static func location(fromSpotlight found: Bool?) -> AppLocation {
        found == false ? .notInstalled : .unknown
    }

    /// The leftover finder's "does it still exist": only a query that ran and found nothing says no, so "cannot
    /// tell" never makes an app's files leftovers.
    static func existence(fromSpotlight found: Bool?) -> Bool {
        found != false
    }

    /// kMDItemCFBundleIdentifier == id on the local computer, synchronous (a few ms when the index is warm). nil when
    /// the query could not be created or run (Spotlight off for the volume, the index being rebuilt).
    static func spotlightKnows(bundleID: BundleID) -> Bool? {
        guard ResourceMatching.isReverseDNS(bundleID.lowercased()) else { return false }
        let escaped = bundleID.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let queryString = "kMDItemCFBundleIdentifier == \"\(escaped)\"c" as CFString
        guard let query = MDQueryCreate(kCFAllocatorDefault, queryString, nil, nil) else {
            Log.scan.error("Spotlight query for \(bundleID, privacy: .private) could not be created")
            return nil
        }
        MDQuerySetSearchScope(query, [kMDQueryScopeComputer] as CFArray, 0)
        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else {
            Log.scan.error("Spotlight query for \(bundleID, privacy: .private) could not run")
            return nil
        }
        return MDQueryGetResultCount(query) > 0
    }
}
