import Foundation
import Testing

/// Every process gets a separate preferences namespace, including concurrent verification runs.
enum TestDefaults {
    private static let run = UUID().uuidString
    // Explicit opt-in for suites that exercise tools and irreversible cleanups.
    static func advanced(_ area: String) -> UserDefaults {
        let defaults = suite(area)
        defaults.set("advanced", forKey: "cleanup.preset")
        defaults.set(false, forKey: "disposal.alwaysTrash")
        return defaults
    }

    static func suite(_ area: String) -> UserDefaults {
        let test = (Test.current?.name ?? UUID().uuidString).filter { $0.isLetter || $0.isNumber }
        let name = "glint.tests.\(run).\(area).\(test)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}
