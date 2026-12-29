import Foundation
import GlintCore
import SwiftUI
@testable import GlintFeatures
import Testing

/// The logic of the pieces Track D moved from the modules into the design system (2026-11-15): what VoiceOver hears and
/// which filter is picked. The look itself is checked by the before / after pixel comparison.
@Suite("Design system pieces moved from the modules")
struct DesignSystemMigrationTests {
    @Test("a check row tells VoiceOver whether its choice is picked, partly picked or not picked",
          arguments: [(GlintCheckState.on, "선택됨"), (.mixed, "일부 선택됨"), (.off, "선택 안 됨")])
    func checkRowVoiceOverValue(state: GlintCheckState, expected: String) {
        // Act
        let value = GlintCheckRowMetrics.accessibilityValue(state)

        // Assert
        #expect(value == expected)
    }

    @Test("a check row keeps the 성능 snapshot row's 30 pt height and 10 pt mark gap")
    func checkRowMeasures() {
        #expect(GlintCheckRowMetrics.defaultHeight == 30)
        #expect(GlintCheckRowMetrics.markSpacing == 10)
        #expect(GlintCheckRowMetrics.inset == GlintTheme.Space.s)
    }

    @Test("picking another filter chip makes it the pick")
    func pickingAnotherChipSelectsIt() {
        // Act
        let picked = GlintFilterChipMetrics.toggled(Optional("1주"), picking: "1달")

        // Assert
        #expect(picked == "1달")
    }

    @Test("picking the chip in force goes back to none (모두)")
    func pickingTheChipInForceClearsIt() {
        // Act
        let picked = GlintFilterChipMetrics.toggled(Optional("1주"), picking: "1주")

        // Assert
        #expect(picked == nil)
    }

    @Test("picking a chip when none is in force selects it")
    func pickingFromNoneSelects() {
        // Act
        let picked = GlintFilterChipMetrics.toggled(String?.none, picking: "6달")

        // Assert
        #expect(picked == "6달")
    }

    @Test("a filter chip reads its count as N개 and keeps the 22 pt capsule")
    func filterChipVoiceOverValueAndMeasures() {
        #expect(GlintFilterChipMetrics.accessibilityValue(count: 12) == "12개")
        #expect(GlintFilterChipMetrics.height == 22 && GlintFilterChipMetrics.inset == 9)
        #expect(GlintFilterChipMetrics.spacing == 6)
    }

    @Test("a size cell that shows a date says so to VoiceOver; a size is read as written")
    func sizeCellVoiceOverLabel() {
        // Act
        let date = GlintReviewSizeCell<CleanupTableRow>.accessibilityLabel(sizeText: "10. 21.", dateText: "10. 21.",
                                                                            showsDate: true)
        let size = GlintReviewSizeCell<CleanupTableRow>.accessibilityLabel(sizeText: "1.2 GB", dateText: "10. 21.",
                                                                            showsDate: false)

        // Assert
        #expect(date == "날짜 10. 21.")
        #expect(size == "1.2 GB")
    }

    @Test("the confirm sheet's destructive hint defaults to 되돌릴 수 없어요")
    func confirmSheetDefaultHint() {
        // Act
        let sheet = GlintConfirmSheet(title: "t", message: "m", confirmTitle: "c", destructive: true) { EmptyRows() }

        // Assert
        #expect(sheet.destructiveHint == "되돌릴 수 없어요")
    }

    @Test("Glint 제거 tells VoiceOver that the Trash part can be undone and the helper and keys cannot")
    func selfRemovalHintIsTrueForTheRun() {
        // Act
        let plan = SelfRemovalPlan(options: SelfRemovalOptions(), unregistersHelper: true, assistantKeys: [.openAI],
                                   dataItems: [], keptItems: [], appBundle: nil, bundleSkip: nil, refusals: [:])
        let hint = SettingsSelfRemovalCopy.confirmHint(plan)

        // Assert
        #expect(hint.contains("다시 꺼낼 수 있지만") && hint.contains("헬퍼 해제와 키 삭제는 되돌릴 수 없어요"))
        #expect(hint != GlintSheetMetrics.irreversibleHint)
    }

    @Test("the menu bar wells keep their 10 / 9 pt inset and 64 pt height")
    func wellMeasures() {
        #expect(GlintWellMetrics.insetH == 10 && GlintWellMetrics.insetV == 9 && GlintWellMetrics.minHeight == 64)
    }

    @Test("the review table keeps its 22 / 70 / 92 pt columns")
    func reviewTableColumns() {
        #expect(GlintReviewTableColumns.check == 22 && GlintReviewTableColumns.size == 70
                && GlintReviewTableColumns.date == 92)
    }
}

private struct EmptyRows: View {
    var body: some View { EmptyView() }
}
