import AppKit
import SwiftUI

// GlintFeatures · SpaceMapParts: what the 공간 지도 module keeps for itself after the Frost v2 migration: the few
// layout sizes the design system has no token for, and the click counter of its bubble and row buttons. Everything
// else (reveal, ring, sizes, glyphs, hairlines, wells, empty states, bands, the confirm sheet) is the shared API.

/// Module sizes with no design-system token (DESIGN.md §6). The rest moved to `GlintTheme.Size` / `Typography`.
enum SpaceMapMetrics {
    /// The inspector strip in the map panel's top band (DESIGN.md §4.5). `GlintInspector` draws the same 44 pt as a
    /// literal; the module keeps its own strip (popover and disabled actions, see SpaceMapInspector).
    static let inspectorHeight: CGFloat = 44
    /// The inspector's text keeps this much beside its actions (`GlintInspector`'s 150).
    static let inspectorTextMinWidth: CGFloat = 150
    /// The inspector in a narrow map panel (§11 minimum window): its labelled actions go on a line of their own under
    /// the text (DESIGN.md §4.5 keeps the labels), in the 44 pt strip's corner radius.
    static let inspectorStackedHeight: CGFloat = 76
    /// What the actions need at their widest short form (a selected folder: 선택 해제 84 · 들어가기 81 · Finder 77 ·
    /// 정보 60, 2 pt apart; measured), so the one-line strip is kept only while they fit beside the text's 150 pt.
    static let inspectorShortActionsWidth: CGFloat = 308
    /// The start screen's text column (every module's idle hero column, `GlintIdleLayout.heroMaxWidth`).
    static let idleColumnMaxWidth: CGFloat = 560
    /// What that column needs for its hero row with the full keycap hint (capsule 262 + 20 + hint 224, measured, and
    /// 2 pt of slack: the default window's column), and with the hint's key and label only (the narrowest column that
    /// keeps the panel beside it). SpaceMapIdleArrangement.
    static let idleColumnNeeds: CGFloat = 508
    static let idleColumnMin: CGFloat = 400
    /// The target panel narrows to this before it moves under the column (`GlintTheme.Size.targetPanelWidth` 340).
    static let targetPanelMinWidth: CGFloat = 280
    /// The text column beside the 232 pt ring on the scanning and moving screens.
    static let runColumnMaxWidth: CGFloat = 420
    /// The live counters panel under that column's text, and how far it narrows at the minimum window (§11).
    static let counterPanelWidth: CGFloat = 360
    static let counterPanelMinWidth: CGFloat = 260
    /// The size-ordered list beside the map narrows from `GlintTheme.Size.mapListWidth` (300) to this in a narrow
    /// detail (§11 minimum window), and to `mapListMinWidth` only when the sidebar is dragged wide as well.
    static let mapListCompactWidth: CGFloat = 240
    static let mapListMinWidth: CGFloat = 200
    /// The "정보" popover.
    static let infoPopoverWidth: CGFloat = 320
    /// Rows of the size-ordered list: 4 pt tighter than a review row (`ReviewItemRow.inset` 14) in the 300 pt column,
    /// with the table-cell checkbox (§6: 16, 15 in a table cell; `ReviewItemRow` draws the same 15 as a literal).
    static let listRowInset: CGFloat = 10
    static let listCheckbox: CGFloat = 15
    /// A row of the done screen's "다음에 해 볼 만한 것" panel (title + detail beside a 30 pt well; 잡동사니's too).
    static let nextRowMinHeight: CGFloat = 48
    /// The done screen's top inset: 40 pt, as 잡동사니's and 최적화's done screens (their result panels need the
    /// height `Space.heroTop` would take). Stands in for the requested design-system `Space.doneTop`.
    static let doneTop: CGFloat = 40
}

// MARK: - Clicks

/// How many clicks pressed the Button whose action is running: 1 for a click, 2 for the second click of a double
/// click, 0 when the keyboard pressed it. SwiftUI runs a Button's action while AppKit handles the mouse-up, so the
/// current event is normally the click itself. `NSApp.currentEvent` is only the last event the app dequeued, though:
/// a press that does not come through the event queue (VoiceOver, Voice Control) would read a click left over from
/// earlier. So a mouse event counts only while it is fresh and belongs to the key window; anything else is 0 (the
/// keyboard rule). VoiceOver presses never get here at all: the bubbles and rows give it a default accessibility
/// action that passes 0 itself. (`clickCount` is only valid on mouse events, so it is read after the type check.)
enum SpaceMapClick {
    /// A mouse event older than this did not press the button that is running now.
    static let freshness: TimeInterval = 0.5

    static var count: Int {
        guard let event = NSApp.currentEvent, isMouse(event.type) else { return 0 }
        return count(clicks: event.clickCount, age: ProcessInfo.processInfo.systemUptime - event.timestamp,
                     inKeyWindow: event.window?.isKeyWindow == true)
    }

    /// The rule itself (tests): a fresh mouse event in the key window counts its clicks (at least 1), anything else 0.
    static func count(clicks: Int, age: TimeInterval, inKeyWindow: Bool) -> Int {
        guard inKeyWindow, age < freshness else { return 0 }
        return max(clicks, 1)
    }

    private static func isMouse(_ type: NSEvent.EventType) -> Bool {
        switch type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp: true
        default: false
        }
    }
}

// MARK: - Accessibility hints

/// What a bubble's or a row's VoiceOver hint says, from what its press does (`SpaceMapStore.pressAction`): the press
/// toggles, or opens a folder that cannot be selected; "들어가기" opens a folder that the press toggles.
enum SpaceMapHint {
    static func text(press: SpaceMapStore.PressAction, selected: Bool, openable: Bool) -> String {
        switch press {
        case .toggle:
            let toggle = selected ? L("누르면 선택을 해제해요", "Click to deselect") : L("누르면 선택해요", "Click to select")
            return openable ? L("\(toggle). 들어가기 동작으로 폴더를 열어요", "\(toggle). Use Open to enter the folder.") : toggle
        case .open:
            return L("누르면 폴더를 열어요", "Click to open folder")
        case .none:
            return ""
        }
    }
}
