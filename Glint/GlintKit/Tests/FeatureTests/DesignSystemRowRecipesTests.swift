import SwiftUI
@testable import GlintFeatures
import Testing

/// The danger row surface and the confirm row metrics the modules moved onto (sweep items 7 and 11, 2026-11-15): which
/// shape a done screen's failure row keeps, when the edge shows, and that each sheet's summary rows keep their old
/// geometry. The look itself is checked by the before / after pixel comparison with Increase Contrast off.
@MainActor
@Suite("Danger row surface and confirm row metrics")
struct DesignSystemRowRecipesTests {
    // MARK: .glintDangerRow

    @Test("a danger row draws its dangerText edge only under Increase Contrast, 1 pt wide")
    func dangerRowEdgeOnlyUnderIncreaseContrast() {
        // Act
        let withContrast = GlintDangerRowShape.edgeLineWidth(increaseContrast: true)
        let withoutContrast = GlintDangerRowShape.edgeLineWidth(increaseContrast: false)

        // Assert
        #expect(withContrast == 1)
        #expect(withoutContrast == nil)
    }

    // Which outline each case draws (a rounded rectangle, or 성능's concentric one) is not something a unit test can
    // see: the done screens' before / after captures with a failed step are the check (research/tools/specs).

    @Test("a danger row is the rounded row shape unless a module asks for the concentric one")
    func dangerRowDefaultsToRounded() {
        #expect(GlintDangerRowShape.standard == .rounded)
    }

    // MARK: GlintConfirmRow.Metrics

    @Test("the standard confirm row keeps its geometry: 14 pt inset, 18 pt symbol column, 12 pt gap, at least 44 pt")
    func standardConfirmRowGeometry() {
        // Arrange
        let metrics = GlintConfirmRow.Metrics.standard

        // Assert
        #expect(metrics.inset == ReviewItemRow.inset && metrics.symbolColumn == ReviewItemRow.checkboxColumn)
        #expect(metrics.spacing == GlintTheme.Space.m)
        #expect(metrics.height == GlintTheme.Space.itemRowHeight && !metrics.fixedHeight)
        #expect(metrics.titleLineLimit == 1 && metrics.detailLineLimit == 1)
        #expect(metrics.titleTruncation == nil && metrics.detailTruncation == nil)
        #expect(!metrics.symbolIsDecorative && !metrics.monospacedDetailDigits && !metrics.fixedValueWidth)
        #expect(metrics.symbolFont == GlintTheme.Typography.glyphRow)
        #expect(metrics.titleFont == GlintTheme.Typography.headline)
        #expect(metrics.valueFont == GlintTheme.Typography.numeralInline)
    }

    @Test("the review-row confirm row is 점검's old summary row: 16 pt glyph, 10 pt gap, 44 pt high, text that wraps")
    func reviewRowConfirmRowIsCheckupsRow() {
        // Arrange
        let metrics = GlintConfirmRow.Metrics.reviewRow

        // Assert
        #expect(metrics.symbolColumn == ReviewItemRow.iconColumn && metrics.spacing == ReviewItemRow.columnSpacing)
        #expect(metrics.height == GlintTheme.Space.itemRowHeight && metrics.fixedHeight)
        #expect(metrics.titleLineLimit == nil && metrics.detailLineLimit == nil)
        #expect(metrics.symbolIsDecorative && metrics.monospacedDetailDigits)
        #expect(metrics.titleFont == GlintTheme.Typography.body && metrics.valueFont == GlintTheme.Typography.bodyNumeral)
        #expect(metrics.symbolFont == GlintTheme.Typography.glyphRow && metrics.inset == ReviewItemRow.inset)
    }

    @Test("점검's hairlines still start where the row text does (inset + glyph column + gap = 40 pt)")
    func reviewRowHairlineStartsAtTheText() {
        #expect(GlintConfirmRow.Metrics.reviewRow.textLeading
                == ReviewItemRow.inset + ReviewItemRow.iconColumn + ReviewItemRow.columnSpacing)
        #expect(GlintConfirmRow.Metrics.reviewRow.textLeading == 40)
    }

    @Test("응용 프로그램's sheet rows keep 56 pt, a 22 pt glyph column, a middle-truncated title and a fixed-width size")
    func appsSheetConfirmRowGeometry() {
        // Arrange
        let metrics = AppsMetrics.confirmRow

        // Assert
        #expect(metrics.inset == AppsMetrics.sheetRowInset && metrics.symbolColumn == AppsMetrics.sheetGlyphColumn)
        #expect(metrics.height == AppsMetrics.sheetRowHeight && metrics.fixedHeight)
        #expect(metrics.symbolFont == GlintTheme.Typography.glyphScopeWell)
        #expect(metrics.titleTruncation == .middle && metrics.detailTruncation == .tail)
        #expect(metrics.fixedValueWidth && !metrics.symbolIsDecorative)
        #expect(metrics.spacing == GlintTheme.Space.m)
        #expect(metrics.titleFont == GlintTheme.Typography.headline && metrics.valueFont == GlintTheme.Typography.numeralInline)
        #expect(metrics.titleLineLimit == 1 && metrics.detailLineLimit == 1 && !metrics.monospacedDetailDigits)
    }

    @Test("응용 프로그램's sheet dividers start at the row text (inset + glyph column + 12 pt)")
    func appsSheetHairlineStartsAtTheText() {
        #expect(AppsMetrics.confirmRow.textLeading
                == AppsMetrics.sheetRowInset + AppsMetrics.sheetGlyphColumn + GlintTheme.Space.m)
    }

    @Test("a path detail truncates at the head in the tertiary path type; a text detail keeps the row's truncation")
    func detailStyleResolvesTruncation() {
        // Arrange
        let metrics = AppsMetrics.confirmRow

        // Act
        let path = GlintConfirmRow.DetailStyle.path
        let text = GlintConfirmRow.DetailStyle.text

        // Assert
        #expect(path.truncation(in: metrics) == .head && path.isTertiary)
        #expect(path.font == GlintTheme.Typography.path)
        #expect(text.truncation(in: metrics) == .tail && !text.isTertiary)
        #expect(text.font == GlintTheme.Typography.caption)
        #expect(text.truncation(in: .standard) == nil)
    }
}
