import Foundation

// Resolve once at launch so that menus, already assembled review rows and confirmations agree.
public enum GlintLanguage {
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
    public static let locale = Locale(identifier: english ? "en_US" : "ko_KR")
    public static let english = !EngineEnvironment.isRunningTests && useEnglish(
        UserDefaults.standard.string(forKey: "display.language"), preferred: Locale.preferredLanguages)
}
