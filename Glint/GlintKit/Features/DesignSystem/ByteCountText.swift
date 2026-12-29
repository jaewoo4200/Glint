// GlintFeatures · ByteCountText: one way to write a byte count everywhere (hero numerals, tiles, badges, the disk
// footer). Decimal units (GB = 10⁹, like Finder), one decimal below 100 of a unit, none above: "742 MB", "2.9 GB",
// "12.3 GB", "128 GB". The same quantity therefore reads the same on every screen.
import Foundation
import GlintCore

enum ByteCountText {
    static let units = ["B", "KB", "MB", "GB", "TB"]

    /// Value and unit apart, for `GlintNumeral` and the tiles.
    static func split(_ bytes: ByteCount) -> (value: String, unit: String) {
        var value = Double(max(bytes, 0))
        var index = 0
        while value >= 1000, index < units.count - 1 {
            value /= 1000
            index += 1
        }
        let text = index == 0 ? String(Int(value)) : (value < 100 ? String(format: "%.1f", value) : String(format: "%.0f", value))
        return (text, units[index])
    }

    /// The unit `split` picks for `bytes`, as an index into `units` (count-ups lock it to the final value's).
    static func unitIndex(_ bytes: ByteCount) -> Int {
        var value = Double(max(bytes, 0))
        var index = 0
        while value >= 1000, index < units.count - 1 {
            value /= 1000
            index += 1
        }
        return index
    }

    /// Written in a fixed unit, by the same decimals rule.
    static func split(_ bytes: ByteCount, unitIndex: Int) -> (value: String, unit: String) {
        let index = min(max(unitIndex, 0), units.count - 1)
        let value = Double(max(bytes, 0)) / pow(1000, Double(index))
        let text = index == 0 ? String(Int(value)) : (value < 100 ? String(format: "%.1f", value) : String(format: "%.0f", value))
        return (text, units[index])
    }

    /// "2.9 GB" in one string.
    static func text(_ bytes: ByteCount) -> String {
        let parts = split(bytes)
        return parts.value + " " + parts.unit
    }

    /// A quantity already in gigabytes (the disk footer's inputs), written by the same rule.
    static func gigabytes(_ gb: Double) -> String { text(ByteCount((gb * 1e9).rounded())) }
}
