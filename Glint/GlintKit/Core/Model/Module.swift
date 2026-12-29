// GlintCore model · Module: the six sidebar modules. Raw values are persisted (scene state, scan summaries, the
// deletion log, the ignore list), so a case is never renamed without keeping its old value readable: `Module(stored:)`
// and `init(from:)` accept the values written before 2026-10-29. UI labels live in GlintFeatures, not here.
import Foundation

public enum Module: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case checkup
    case cleanup
    case applications
    case clutter
    case spaceMap
    case performance

    public var id: String { rawValue }

    /// A raw value as it was stored, including the two that builds before 2026-10-29 wrote (names a design rule later
    /// retired: DESIGN.md §12.1, §16-6). Use this, not `init(rawValue:)`, for anything read back from disk or from
    /// launch arguments.
    public init?(stored: String) {
        if let module = Module(rawValue: stored) {
            self = module
        } else if let module = Module.retiredRawValues[stored] {
            self = module
        } else {
            return nil
        }
    }

    /// Values written by builds before 2026-10-29. Read only; nothing writes them again.
    private static let retiredRawValues: [String: Module] = ["smartCare": .checkup, "spaceLens": .spaceMap]

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let stored = try container.decode(String.self)
        guard let module = Module(stored: stored) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "unknown module \"\(stored)\"")
        }
        self = module
    }
}

public typealias ByteCount = Int64

/// Tri-state for category rows and "select all".
public enum SelectionState: Sendable, Hashable { case none, some, all }
