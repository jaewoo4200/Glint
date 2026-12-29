import GlintCore
import SwiftUI

/// How each module presents itself: Glint's own names and symbols (research/design/DESIGN.md §8, §12.1).
/// Korean-only labels; the English tail appears only with the "영어 병기" setting (sidebar rows and eyebrows).
extension Module {
    public var title: LocalizedStringKey { LocalizedStringKey(plainTitle) }

    /// Used for the sidebar, the window title and VoiceOver.
    public var plainTitle: String {
        switch self {
        case .checkup: L("점검", "Checkup")
        case .cleanup: L("정리", "Cleanup")
        case .applications: L("앱", "Apps")
        case .clutter: L("잡동사니", "Clutter")
        case .spaceMap: L("공간 지도", "Space Map")
        case .performance: L("성능", "Performance")
        }
    }

    /// English tail for `GlintEyebrow` (uppercased there) and the sidebar row, shown only with "영어 병기".
    public var eyebrowEnglish: String {
        switch self {
        case .checkup: "checkup"
        case .cleanup: "cleanup"
        case .applications: "apps"
        case .clutter: "clutter"
        case .spaceMap: "space map"
        case .performance: "performance"
        }
    }

    public var subtitle: LocalizedStringKey {
        switch self {
        case .checkup: LocalizedStringKey(L("정리, 앱, 잡동사니, 성능을 한꺼번에 살펴보고 다시 만들어지는 안전한 항목만 미리 골라 둡니다.", "Check Cleanup, Apps, Clutter and Performance. Only safe, regenerable items are selected by default."))
        case .cleanup: LocalizedStringKey(L("시스템 정크 · 개발자 캐시 · 휴지통", "System junk · Developer caches · Trash"))
        case .applications: LocalizedStringKey(L("잔여 파일 · 설치 파일 · 안 쓰는 앱", "Leftovers · Installers · Unused apps"))
        case .clutter: LocalizedStringKey(L("큰 파일 · 오래된 파일 · 중복", "Large files · Old files · Duplicates"))
        case .spaceMap: LocalizedStringKey(L("디스크를 한눈에", "See your disk at a glance"))
        case .performance: LocalizedStringKey(L("유지관리 작업 · 로그인 항목", "Maintenance · Login items"))
        }
    }

    public var symbol: String {
        switch self {
        case .checkup: "stethoscope"
        case .cleanup: "bubbles.and.sparkles"
        case .applications: "square.grid.2x2"
        case .clutter: "tray.full"
        case .spaceMap: "circle.hexagongrid"
        case .performance: "gauge.with.dots.needle.67percent"
        }
    }
}
