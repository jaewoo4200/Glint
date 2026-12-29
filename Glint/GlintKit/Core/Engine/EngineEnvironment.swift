import Foundation
import MachO

/// How the live engines are built.
///
/// Test guard: in a test process (an XCTest or Swift Testing runner) the environment must name fixture prefixes.
/// Building one without them traps, and `refusal(forRoot:)` refuses every root that is not at or beneath a prefix
/// with `Refusal.outsideTestFixture`, so a test that builds a live engine by mistake cannot reach the real
/// `~/.Trash`. The real app passes no prefixes. Pure value code: the guard itself touches no file.
public struct EngineEnvironment: Sendable, Hashable {
    /// Catalog "~" paths resolve against this, never NSHomeDirectory() directly.
    public let home: URL
    /// Fixture roots (absolute, normalized by `normalized(_:)`). nil only in the real app.
    public let allowedPrefixes: [String]?
    /// Detected, never passed in: a test cannot opt out of the guard.
    public let isTestProcess: Bool
    /// A fixture's stand-in for "/": absolute catalog roots (/Library/Caches, /private/var/log/asl) resolve beneath
    /// it, so the system categories can be exercised on a fixture. nil in the real app (paths stay absolute).
    public let systemRoot: String?

    /// Traps when `check` reports a problem (for example a test process without fixture prefixes).
    public init(home: URL, allowedPrefixes: [String]?, systemRoot: String? = nil) {
        let isTestProcess = Self.isRunningTests
        if let problem = Self.check(home: home, allowedPrefixes: allowedPrefixes, isTestProcess: isTestProcess) {
            fatalError("EngineEnvironment: \(problem)")
        }
        self.home = home
        self.allowedPrefixes = allowedPrefixes?.map(Self.normalized)
        self.isTestProcess = isTestProcess
        self.systemRoot = systemRoot.map(Self.normalized)
    }

    /// The real app: the user's home folder, no prefixes. Traps in a test process.
    public static func live() -> EngineEnvironment {
        EngineEnvironment(home: URL.homeDirectory, allowedPrefixes: nil)
    }

    /// A fixture: `home` defaults to `<root>/home`; `root` is the only allowed prefix.
    public static func fixture(root: URL, home: URL? = nil) -> EngineEnvironment {
        EngineEnvironment(home: home ?? root.appending(path: "home", directoryHint: .isDirectory),
                          allowedPrefixes: [root.path(percentEncoded: false)],
                          systemRoot: root.appending(path: "system", directoryHint: .isDirectory).path(percentEncoded: false))
    }

    public var homePath: String { Self.normalized(home.path(percentEncoded: false)) }

    /// Expands a leading "~" against `home`; an absolute path goes beneath `systemRoot` when one is set.
    public func expand(_ path: String) -> String {
        if path == "~" { return homePath }
        if path.hasPrefix("~/") { return homePath + path.dropFirst(1) }
        if let systemRoot, path.hasPrefix("/") { return systemRoot + Self.normalized(path) }
        return path
    }

    /// The inverse of `expand` for a system path: what the privileged helper must be told (never a fixture path).
    public func systemPath(_ path: String) -> String {
        guard let systemRoot, path.hasPrefix(systemRoot + "/") else { return path }
        return String(path.dropFirst(systemRoot.count))
    }

    /// The guard for one deletion root, applied before anything opens it. nil: allowed.
    public func refusal(forRoot path: String) -> Refusal? {
        guard let prefixes = allowedPrefixes else { return isTestProcess ? .outsideTestFixture : nil }
        let components = Self.components(Self.normalized(path))
        guard path.hasPrefix("/"), !components.contains(where: { $0 == "." || $0 == ".." }) else {
            return .outsideTestFixture
        }
        let admitted = prefixes.contains { prefix in
            let p = Self.components(prefix)
            return components.count >= p.count && Array(components.prefix(p.count)) == p
        }
        return admitted ? nil : .outsideTestFixture
    }

    // MARK: Guard rules

    public enum Problem: Error, Sendable, Hashable, CustomStringConvertible {
        case missingFixturePrefixes
        case emptyPrefixList
        case invalidPrefix(String)
        case homeOutsideFixture(String)

        public var description: String {
            switch self {
            case .missingFixturePrefixes: "a test process must pass allowedPrefixes (the fixture root)"
            case .emptyPrefixList: "allowedPrefixes is empty"
            case .invalidPrefix(let p): "allowedPrefixes entry \(p) must be an absolute path below /, without . or .."
            case .homeOutsideFixture(let h): "home \(h) is outside every allowed prefix"
            }
        }
    }

    public static func check(home: URL, allowedPrefixes: [String]?, isTestProcess: Bool) -> Problem? {
        guard let prefixes = allowedPrefixes else { return isTestProcess ? .missingFixturePrefixes : nil }
        guard !prefixes.isEmpty else { return .emptyPrefixList }
        for prefix in prefixes {
            let c = components(normalized(prefix))
            if !prefix.hasPrefix("/") || c.isEmpty || c.contains(where: { $0 == "." || $0 == ".." }) {
                return .invalidPrefix(prefix)
            }
        }
        if isTestProcess {
            let homePath = home.path(percentEncoded: false)
            let probe = EngineEnvironment(unchecked: home, prefixes: prefixes.map(normalized), isTestProcess: true)
            if probe.refusal(forRoot: homePath) != nil { return .homeOutsideFixture(homePath) }
        }
        return nil
    }

    private init(unchecked home: URL, prefixes: [String], isTestProcess: Bool) {
        self.home = home
        allowedPrefixes = prefixes
        self.isTestProcess = isTestProcess
        systemRoot = nil
    }

    /// Collapses repeated and trailing "/" and spells the boot volume's /var, /tmp and /etc symlinks as their
    /// /private targets, so a fixture made under `FileManager.temporaryDirectory` (/var/folders/…) matches the
    /// canonical paths roots carry (/private/var/folders/…). Does not resolve "." or "..".
    public static func normalized(_ path: String) -> String {
        var c = components(path)
        if path.hasPrefix("/"), let first = c.first, ["var", "tmp", "etc"].contains(first) {
            c.insert("private", at: 0)
        }
        return (path.hasPrefix("/") ? "/" : "") + c.joined(separator: "/")
    }

    static func components(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    // MARK: Test-process detection

    public static let isRunningTests: Bool = detectTestProcess(
        environment: ProcessInfo.processInfo.environment,
        processName: ProcessInfo.processInfo.processName,
        loadedImages: loadedImagePaths())

    public static func detectTestProcess(environment: [String: String], processName: String,
                                         loadedImages: [String]) -> Bool {
        let variables = ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"]
        if variables.contains(where: { environment[$0] != nil }) { return true }
        if ["xctest", "swiftpm-testing-helper"].contains(processName) { return true }
        return loadedImages.contains { $0.contains("/XCTest.framework/") || $0.contains("/Testing.framework/") }
    }

    /// dyld's in-memory list of loaded images (no file access).
    static func loadedImagePaths() -> [String] {
        (0..<_dyld_image_count()).compactMap { i in _dyld_get_image_name(i).map { String(cString: $0) } }
    }
}
