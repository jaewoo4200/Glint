// GlintCore model · Patterns: name patterns used by catalogs, ignore rules and classifiers.
import Foundation

public struct NamePattern: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, Hashable { case exact, prefix, suffix, contains }
    public var value: String
    public var kind: Kind

    public init(value: String, kind: Kind) {
        self.value = value
        self.kind = kind
    }

    public static func exact(_ v: String) -> NamePattern { NamePattern(value: v, kind: .exact) }
    public static func prefix(_ v: String) -> NamePattern { NamePattern(value: v, kind: .prefix) }
    public static func suffix(_ v: String) -> NamePattern { NamePattern(value: v, kind: .suffix) }
    public static func contains(_ v: String) -> NamePattern { NamePattern(value: v, kind: .contains) }

    /// Case-insensitive match on a single path component.
    public func matches(_ name: String) -> Bool {
        let n = name.lowercased(), v = value.lowercased()
        switch kind {
        case .exact: return n == v
        case .prefix: return n.hasPrefix(v)
        case .suffix: return n.hasSuffix(v)
        case .contains: return n.contains(v)
        }
    }
}

extension Array where Element == NamePattern {
    public func matches(_ name: String) -> Bool { contains { $0.matches(name) } }
}
