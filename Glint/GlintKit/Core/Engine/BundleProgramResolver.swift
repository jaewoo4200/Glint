// GlintCore engine · BundleProgramResolver: is a launchd job's BundleProgram there? BundleProgram is relative to the
// bundle that owns the job (SMAppService), so the owner is found first: the app bundle the plist itself sits in
// (".../X.app/Contents/Library/LaunchAgents/job.plist"), else the apps named by AssociatedBundleIdentifiers.
//
//   owner found and <bundle>/<BundleProgram> exists       -> true
//   every associated app definitely not installed           -> false (the only "missing")
//   anything else (program missing in an installed app, a lookup that cannot answer, no owner, EPERM/EACCES,
//   a program path that climbs out of the bundle)          -> nil, never "broken" (2026-11-03 rule)
import Foundation

public enum BundleProgramResolver {
    /// The `.app` bundle a plist lives in, when it sits in that bundle's Contents.
    public static func owningBundle(ofPlist url: URL) -> URL? {
        let components = url.standardizedFileURL.pathComponents
        guard let index = components.lastIndex(where: { $0.lowercased().hasSuffix(".app") }),
              components.indices.contains(index + 1), components[index + 1] == "Contents" else { return nil }
        return URL(filePath: NSString.path(withComponents: Array(components[...index])), directoryHint: .isDirectory)
    }

    /// A relative path that stays inside the bundle.
    static func isContained(_ bundleProgram: String) -> Bool {
        let parts = bundleProgram.split(separator: "/", omittingEmptySubsequences: true)
        return !bundleProgram.hasPrefix("/") && !parts.isEmpty && !parts.contains { $0 == ".." || $0 == "." }
            && !bundleProgram.contains("\0")
    }

    /// Existence of the program inside one known bundle: true, false (ENOENT) or nil.
    static func programExists(_ bundleProgram: String, in bundle: URL) -> Bool? {
        guard isContained(bundleProgram) else { return nil }
        return LibraryIndexer.programExists(at: bundle.appending(path: bundleProgram).path(percentEncoded: false))
    }

    /// The verdict from the plist location alone (no lookup): true when the owning bundle holds the program.
    public static func verdictFromLocation(plistURL: URL, bundleProgram: String) -> Bool? {
        guard let bundle = owningBundle(ofPlist: plistURL) else { return nil }
        return programExists(bundleProgram, in: bundle) == true ? true : nil
    }

    /// The full verdict, asking `locate` for each associated bundle identifier.
    public static func resolve(_ job: LaunchdJob, locate: AppLocator) async -> Bool? {
        guard let bundleProgram = job.bundleProgram, isContained(bundleProgram) else { return nil }
        if let fromLocation = verdictFromLocation(plistURL: job.plistURL, bundleProgram: bundleProgram) { return fromLocation }
        if owningBundle(ofPlist: job.plistURL) != nil { return nil }   // its own bundle is there: never missing
        guard !job.associatedBundleIDs.isEmpty else { return nil }
        var allMissing = true
        for id in job.associatedBundleIDs {
            switch await locate(id) {
            case .installed(let bundles):
                allMissing = false
                if bundles.contains(where: { programExists(bundleProgram, in: $0) == true }) { return true }
            case .notInstalled:
                continue
            case .unknown:
                allMissing = false
            }
        }
        return allMissing ? false : nil
    }
}
