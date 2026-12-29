import GlintCore
import SwiftUI

struct SpaceReport: View {
    let before: ByteCount?
    let after: ByteCount?
    let planned: ByteCount
    let removed: ByteCount
    let trash: ByteCount
    let protected: Int
    let skipped: Int
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            Label(L("여유 공간 변화와 처리 내역", "Space & cleanup details"), systemImage: "chart.bar.doc.horizontal")
        }
        .sheet(isPresented: $open) {
            VStack(alignment: .leading, spacing: 14) {
                Text(L("정리 보고서", "Cleanup report")).font(.title2.bold())
                LabeledContent(L("시동 디스크 · 정리 전", "Startup disk · Before"), value: measure(before))
                LabeledContent(L("시동 디스크 · 정리 후", "Startup disk · After"), value: measure(after))
                Text(SpaceReading.summary(before: before, after: after)).bold()
                Divider()
                LabeledContent(L("실행 계획에 포함된 파일", "Files in the plan"), value: measure(planned))
                LabeledContent(L("삭제 처리량", "Removed"), value: measure(removed))
                LabeledContent(L("휴지통으로 이동", "Moved to Trash"), value: measure(trash))
                LabeledContent(L("실행 전 보호·권한 제외", "Protected or excluded before running"), value: String(protected))
                LabeledContent(L("실행 중 건너뜀·실패", "Skipped or failed while running"), value: String(skipped))
                Text(L("처리량은 파일 크기 기준이에요. 휴지통에 있는 파일은 계속 공간을 차지해요. APFS 스냅샷, 공유 블록과 다른 앱의 작업으로 실제 여유 공간 변화는 다를 수 있어요.",
                       "File sizes describe the work performed. Trash still uses space. APFS snapshots, shared blocks and other activity affect the measured change."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); Button(L("닫기", "Close")) { open = false }.keyboardShortcut(.cancelAction) }
            }.monospacedDigit().padding(24).frame(width: 480)
        }
    }

    private func measure(_ bytes: ByteCount?) -> String {
        guard let bytes, bytes >= 0 else { return L("측정 불가", "Unavailable") }
        return CleanupFormat.bytes(bytes)
    }
}
