import GlintAutomationCore
import Foundation

// Resolve once at launch so that menus, already assembled review rows and confirmations agree.
public enum GlintLanguage {
    public static func useEnglish(_ choice: String?, preferred: [String]) -> Bool {
        AutomationLanguage.useEnglish(choice, preferred: preferred)
    }
    public static let locale = Locale(identifier: english ? "en_US" : "ko_KR")
    public static let english = !EngineEnvironment.isRunningTests && useEnglish(
        UserDefaults.standard.string(forKey: "display.language"), preferred: Locale.preferredLanguages)
}
