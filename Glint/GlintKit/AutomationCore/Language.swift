import Foundation

public enum AutomationLanguage {
    public static func useEnglish(_ choice: String?, preferred: [String]) -> Bool {
        if choice == "en" || choice == "ko" { return choice == "en" }
        for language in preferred {
            switch Locale(identifier: language).language.languageCode?.identifier {
            case "ko": return false
            case "en": return true
            default: continue
            }
        }
        return false
    }

    static let english = !["xctest", "swiftpm-testing-helper"].contains(ProcessInfo.processInfo.processName)
        && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
        && useEnglish(UserDefaults.standard.string(forKey: "display.language"), preferred: Locale.preferredLanguages)
}

public func automationText(_ korean: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
    AutomationLanguage.english ? english() : korean()
}
