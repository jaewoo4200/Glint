// GlintCore engine · BrokenItemClassifier: the verdicts behind SmartSelectRule.brokenAndOlderThan.
//
// Broken preferences (SYNTHESIS a.1, reconstructed from the original's scan): a top-level `.plist` that is not a
// lock file, not hidden, larger than zero bytes and that PropertyListSerialization cannot parse. Broken launch
// agents: a job plist whose Program / ProgramArguments[0] points at an absolute path that no longer exists. A plist
// without any program key, or with a BundleProgram (relative to an app we cannot resolve here), is "unknown", never
// broken (uninstaller review M3, SYNTHESIS f.9 item 3).
import Darwin
import Foundation

public enum BrokenItemClassifier {
    public static func isBroken(path: String, check: BrokenCheck) -> Bool {
        switch check {
        case .preferencesPlist: isBrokenPreferences(path)
        case .launchdJob: isBrokenLaunchdJob(path)
        }
    }

    static func isBrokenPreferences(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        guard name.hasSuffix(".plist"), !name.hasPrefix("."), !name.hasSuffix(".lockfile") else { return false }
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size > 0 else { return false }
        guard let data = try? Data(contentsOf: URL(filePath: path)) else { return false }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) == nil
    }

    static func isBrokenLaunchdJob(_ path: String) -> Bool {
        guard path.hasSuffix(".plist") else { return false }
        let job = LibraryIndexer.launchdJob(plistURL: URL(filePath: path), domain: .gui(uid: getuid()))
        if job.isPlaceholder { return false }                 // no program key at all: unknown, not broken
        guard job.bundleProgram == nil else { return false }   // relative to an app bundle: unknown here
        guard let target = job.program ?? job.firstArgument, target.hasPrefix("/") else { return false }
        return job.programExists == false && !target.hasPrefix("/Volumes/")
    }
}
