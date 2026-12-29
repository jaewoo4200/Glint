import SwiftUI

// GlintFeatures · GlintDangerRowShape: the shapes a failed / skipped row's surface (`.glintDangerRow(shape:)`, §10.11
// 실패 행) can take, and when its Increase Contrast edge shows. Every done screen's failure row draws through
// `.glintDangerRow`; the shape only keeps each module's own corner (§17.7).

/// The shape of a danger row's surface. `.rounded` is the row shape of every done screen; `.concentric` is 성능's
/// run panel row, whose corners follow the panel it sits in (never tighter than the row radius).
enum GlintDangerRowShape: Equatable {
    /// `RoundedRectangle(cornerRadius: Radius.row, style: .continuous)`.
    case rounded
    /// `ConcentricRectangle(corners: .concentric(minimum: .fixed(Radius.row)))`.
    case concentric

    /// The shape a row gets when its module asks for none.
    static let standard: GlintDangerRowShape = .rounded

    /// The edge drawn under Increase Contrast (§9: a soft fill alone is not a boundary there).
    static let contrastEdgeWidth: CGFloat = 1

    /// The corner radius of `.rounded`, and the minimum of `.concentric`.
    var cornerRadius: CGFloat { GlintTheme.Radius.row }

    /// The dangerText edge's width, or nil when no edge is drawn (Increase Contrast off: the row is the soft fill only).
    static func edgeLineWidth(increaseContrast: Bool) -> CGFloat? {
        increaseContrast ? contrastEdgeWidth : nil
    }
}
