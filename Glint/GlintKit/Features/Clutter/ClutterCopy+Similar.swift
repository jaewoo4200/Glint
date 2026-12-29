import Foundation
import GlintCore

// Copy of the similar-images tab and the downloads tab's unfinished downloads (one place, so the cards, the table's
// badges, the chips and the confirm sheet agree).
extension ClutterCopy {
    // MARK: Unfinished downloads

    /// A download its browser may still be writing: never selectable, and this is why.
    static let arrivingReason = L("받는 중일 수 있어요", "May still be downloading")
    /// The downloads tab's chip that narrows the list to unfinished downloads.
    static let incompleteFilterTitle = L("미완료", "Incomplete")

    /// Display names belong here (the engine only knows bundle ids).
    static func browserName(_ browser: DownloadBrowser) -> String {
        switch browser {
        case .chrome: "Chrome"
        case .chromium: "Chromium"
        case .edge: "Edge"
        case .brave: "Brave"
        case .vivaldi: "Vivaldi"
        case .arc: "Arc"
        case .chromiumFamily: L("Chromium 계열", "Chromium-based")
        case .firefox: "Firefox"
        case .safari: "Safari"
        }
    }

    /// Whole percent of an unfinished download, rounded ("41 %"), when its total is known.
    static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded())) %"
    }

    /// The row badge: "미완료 · 41 % · Chrome", or "미완료 · Firefox" when the browser recorded no total.
    static func incompleteBadge(_ download: IncompleteDownload) -> String {
        let parts = [L("미완료", "Incomplete"), download.fraction.map(percent), browserName(download.browser)].compactMap(\.self)
        return parts.joined(separator: " · ")
    }

    /// The badge's VoiceOver words: how much has arrived, of what, from which browser.
    static func incompleteLabel(_ download: IncompleteDownload) -> String {
        let received = bytes(download.receivedBytes)
        let total = download.totalBytes.map { " / \(bytes($0))" } ?? ""
        return L("\(browserName(download.browser))에서 덜 받은 항목, \(received)\(total) 받음", "Incomplete download from \(browserName(download.browser)), received \(received)\(total)")
    }

    /// The downloads panel's reason line while the "미완료" chip is on.
    static let incompleteReason = L("브라우저가 다 받지 못한 항목이에요. 받는 중일 수 있는 항목은 고를 수 없어요.", "The browser didn’t finish these downloads. Active downloads cannot be selected.")

    // MARK: Similar images

    static let similarTitle = L("유사 이미지", "Similar photos")
    /// The keeper's mark on its card (it has no checkbox there).
    static let keeperBadge = L("보관", "Keep")
    static let similarReason = L("비슷해 보이는 사진이에요. 그룹마다 한 장은 보관해요. 사진의 메뉴에서 보관할 사진을 바꿀 수 있어요.", "Photos look similar. Keep at least one per group. Change which photo to keep in its menu.")

    /// "4032 × 3024": the picture's size as shown.
    static func dimensions(_ size: ImageDimensions) -> String {
        "\(size.width.formatted(.number.grouping(.never))) × \(size.height.formatted(.number.grouping(.never)))"
    }

    /// The group band's numbers: "사진 3장 · 회수 가능 3.5 MB".
    static func similarGroupDetail(_ group: SimilarImageGroup) -> String {
        L("사진 \(group.files.count.formatted())장 · 회수 가능 \(bytes(group.reclaimableBytes))", "\(group.files.count.formatted()) photos · \(bytes(group.reclaimableBytes)) reclaimable")
    }

    /// Pictures the scan did not compare (over its limit): said plainly under the panel header.
    static func notCompared(_ count: Int) -> String {
        L("사진이 많아 \(count.formatted())장은 비교하지 않았어요", "Skipped \(count.formatted()) photos due to the comparison limit")
    }

    /// Pictures the scan could not read or open (so they are in no group).
    static func unreadable(_ count: Int) -> String {
        L("읽지 못한 사진 \(count.formatted())장은 비교하지 않았어요", "Skipped \(count.formatted()) unreadable photos")
    }
}
