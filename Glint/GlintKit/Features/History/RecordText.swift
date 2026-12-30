import Foundation
import GlintCore

/// Dates, sizes and counts for the History sheet, the ignore list and the menu bar window (DESIGN.md §12.1):
/// absolute date with the relative one ("2026. 10. 21. · 3일 전"), time as "오후 9:42", "12.4 GB", "3,408".
/// Korean formats regardless of the system region, so the copy reads the same on every Mac.
enum RecordText {
    static func actionAdvice(_ reason: String?) -> String {
        let key = reason?.lowercased() ?? ""
        if key.contains("permission") || key.contains("denied") || key.contains("access") {
            return L("접근 권한을 확인한 뒤 다시 검사하세요.", "Check access permissions, then scan again.")
        }
        if key.contains("running") || key.contains("busy") || key.contains("inuse") {
            return L("사용 중인 앱을 종료한 뒤 다시 검사하세요.", "Quit the app using this item, then scan again.")
        }
        if key.contains("changed") || key.contains("missing") || key.contains("vanished") {
            return L("항목이 바뀌었거나 사라졌어요. 현재 위치를 확인하세요.", "The item changed or disappeared. Check its current location.")
        }
        return L("원래 위치와 휴지통을 확인한 뒤 다시 검사하세요.", "Check the original location and Trash before rescanning.")
    }

    static let locale = GlintLanguage.locale

    /// "2026. 10. 21."
    static func day(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .numeric, time: .omitted, locale: locale))
    }

    /// "오후 9:42"
    static func time(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale))
    }

    /// Within today "방금", "5분 전", "2시간 전"; before today the calendar days of `relativeDays` ("어제", "13일 전",
    /// then months), never weeks, so a date reads the same here, in the menu bar window ("마지막 점검이 13일 전이에요")
    /// and on every other surface that names a day (§12.1 "3일 전", §10.14 "오늘/어제/N일 전").
    static func relative(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard daysSince(date, now: now, calendar: calendar) == 0 else {
            return relativeDays(from: date, now: now, calendar: calendar)
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .full
        return formatter.localizedString(for: min(date, now), relativeTo: now)
    }

    /// Whole calendar days from `date` to `now` (0 = today), never negative.
    static func daysSince(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> Int {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        return max(days, 0)
    }

    /// "오늘", "어제", "13일 전" (calendar days, never weeks); from 30 days on "3개월 전", from 365 "1년 전" (a rule
    /// added three months ago does not read "102일 전").
    static func relativeDays(_ days: Int) -> String {
        switch days {
        case ...0: L("오늘", "Today")
        case 1: L("어제", "Yesterday")
        case ..<30: L("\(count(days))일 전", "\(count(days)) days ago")
        case ..<365: L("\(count(max(days / 30, 1)))개월 전", "\(count(max(days / 30, 1))) months ago")
        default: L("\(count(days / 365))년 전", "\(count(days / 365)) years ago")
        }
    }

    /// `relativeDays` for `date` seen from `now`.
    static func relativeDays(from date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        relativeDays(daysSince(date, now: now, calendar: calendar))
    }

    /// "2026. 10. 21. · 3일 전"
    static func dayAndRelative(_ date: Date) -> String { "\(day(date)) · \(relative(date))" }

    /// "2026. 10. 21. 오후 9:42 · 3일 전"
    static func stamp(_ date: Date) -> String { "\(day(date)) \(time(date)) · \(relative(date))" }

    /// "12.4 GB" (the same rounding as every other screen: ByteCountText).
    static func bytes(_ bytes: ByteCount) -> String {
        let parts = ByteCountText.split(bytes)
        return "\(parts.value) \(parts.unit)"
    }

    /// "3,408"
    static func count(_ n: Int) -> String { n.formatted(.number.locale(locale)) }

    /// "47 %": a space before the unit (§12.1, "12.4 GB"), the one spelling every surface should use for a share.
    static func percent(_ value: Int) -> String { "\(value) %" }

    /// "47 %" from 0...1, rounded to the nearest whole percent.
    static func percent(fraction: Double) -> String {
        percent(Int((min(max(fraction, 0), 1) * 100).rounded()))
    }

    /// "~/Library/Caches/…" for paths under the signed-in user's home; other paths unchanged.
    static func abbreviated(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let trimmed = home.hasSuffix("/") ? String(home.dropLast()) : home
        if path == trimmed { return "~" }
        if path.hasPrefix(trimmed + "/") { return "~" + path.dropFirst(trimmed.count) }
        return path
    }

    /// One plain sentence for a failed store call (never the raw error).
    static func failure(_ error: GlintError) -> String {
        switch error {
        case .ignoreListUnavailable: L("무시 목록 파일을 읽을 수 없어요.", "Couldn’t read Ignore List.")
        case .corruptStore: L("기록 파일을 읽거나 저장하지 못했어요.", "Couldn’t read or save history.")
        case .notFound: L("항목을 찾지 못했어요.", "Item missing.")
        case .permissionDenied(_, let code) where code == EEXIST: L("같은 이름의 항목이 이미 있어요.", "An item with this name already exists.")
        case .permissionDenied, .needsAdministrator: L("권한이 없어 바꾸지 못했어요.", "Permission denied.")
        case .fullDiskAccessRequired: L("전체 디스크 접근이 필요해요.", "Full Disk Access required.")
        case .posix: L("디스크에 쓰지 못했어요.", "Couldn’t write to disk.")
        case .cancelled: L("취소했어요.", "Canceled.")
        default: L("알 수 없는 문제로 바꾸지 못했어요.", "An unknown error prevented the change.")
        }
    }
}
