import Foundation

/// Only governs junk in Checkup and Cleanup. Never widens a candidate's original method.
public enum CleanupPreset: String, Sendable, CaseIterable {
    case safe, standard, advanced
    public static let key = "cleanup.preset"

    public static func read(_ defaults: UserDefaults) -> Self {
        if let raw = defaults.string(forKey: key) { return Self(rawValue: raw) ?? .safe }
        // An explicit legacy preference may opt into caches. Never migrate into Advanced.
        return defaults.object(forKey: "disposal.alwaysTrash") as? Bool == false ? .standard : .safe
    }

    private static let caches: Set<String> = ["userCaches", "electronCaches", "xcodeDerivedData",
        "simulatorCaches", "xcodeDocumentationCache", "devHomebrew", "devPython", "devApple", "devGo"]

    public func allowedMethod(for c: Candidate) -> DisposalMethod? {
        guard case .junk(let id) = c.origin else { return c.preferredDisposal }
        if self == .advanced { return c.preferredDisposal }
        if c.mustRemovePermanently || c.helperKind != nil || id == "userTrash" || id == "volumeTrash" { return nil }
        if case .tool = c.preferredDisposal { return nil }
        if self == .standard, Self.caches.contains(id) { return c.preferredDisposal }
        return .moveToTrash
    }

    public func allows(_ item: PlannedDisposal) -> Bool {
        guard case .junk = item.candidate.origin else { return true }
        if item.candidate.origin == .junk(category: GlintJunkCatalog.icloudTrashID) { return false }
        guard let method = allowedMethod(for: item.candidate) else { return false }
        return method == item.method || item.method == .moveToTrash
    }
}
