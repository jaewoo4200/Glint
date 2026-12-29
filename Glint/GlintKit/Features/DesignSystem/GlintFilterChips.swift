import SwiftUI

// GlintFeatures · GlintFilterChips: a row of filter chips (DESIGN.md §17.7). Moved unchanged from the 잡동사니 module's
// ClutterAgeChips / ClutterAgeChip and the '미완료' chip beside them (Track D, 2026-11-15).

/// A row of filter chips with one VoiceOver label for the group ("받은 지 얼마나 지났는지"); the chips stay separate
/// elements inside it. Put `GlintFilterChip`s and, between two filters that combine, a `GlintFilterChipDivider` in it.
struct GlintFilterChips<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: GlintFilterChipMetrics.spacing) {
            content
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// One filter chip: a capsule that is sunken with the control stroke when off, and accent-soft with the accent stroke
/// and accent ink when on (shape and ink, not colour alone: the on chip carries a check). The title and the count of
/// what it keeps sit side by side. A real button, so Tab, Space and VoiceOver ("선택됨") work; VoiceOver reads `label`
/// and the count as "N개".
struct GlintFilterChip: View {
    let title: String
    let count: Int
    let isOn: Bool
    let label: String
    let action: () -> Void
    @Environment(\.glintPalette) private var p

    var body: some View {
        Button(action: action) {
            HStack(spacing: GlintFilterChipMetrics.contentSpacing) {
                if isOn {
                    Image(systemName: "checkmark").font(GlintTheme.Typography.glyphSeparator.weight(.bold))
                        .accessibilityHidden(true)
                }
                Text(title).font(GlintTheme.Typography.badge)
                Text(count.formatted()).font(GlintTheme.Typography.badge).monospacedDigit()
            }
            .foregroundStyle(isOn ? p.accentText : p.textSecondary)
            .padding(.horizontal, GlintFilterChipMetrics.inset)
            .frame(height: GlintFilterChipMetrics.height)
            .background(Capsule().fill(isOn ? p.accentSoft : p.sunken))
            .overlay(Capsule().strokeBorder(isOn ? p.accentStroke : p.controlStroke, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(label)
        .accessibilityValue(GlintFilterChipMetrics.accessibilityValue(count: count))
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
    }
}

/// The vertical hairline between two filters of one chip row that combine (an age chip and the '미완료' chip).
struct GlintFilterChipDivider: View {
    var body: some View {
        GlintHairline(axis: .vertical)
            .frame(height: GlintFilterChipMetrics.height - GlintFilterChipMetrics.dividerShortfall)
            .padding(.horizontal, GlintFilterChipMetrics.dividerInset)
    }
}

/// The chips' measures, their VoiceOver value and the one-pick rule.
enum GlintFilterChipMetrics {
    static let height: CGFloat = 22
    /// Beside the words.
    static let inset: CGFloat = 9
    /// Between the chips of a row: 6 pt.
    static let spacing: CGFloat = GlintTheme.Space.xs + GlintTheme.Space.xxs
    /// Between the check, the title and the count.
    static let contentSpacing: CGFloat = GlintTheme.Space.xs
    /// The divider is this much shorter than a chip, and keeps this much room on each side.
    static let dividerShortfall: CGFloat = 6
    static let dividerInset: CGFloat = GlintTheme.Space.xxs

    /// "12개".
    static func accessibilityValue(count: Int) -> String { L("\(count)개", "\(count)") }

    /// One pick at a time: picking the chip in force goes back to none (모두); any other chip becomes the pick.
    static func toggled<Value: Equatable>(_ current: Value?, picking value: Value) -> Value? {
        current == value ? nil : value
    }
}
