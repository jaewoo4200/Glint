import SwiftUI
import GlintCore

/// No paths, names, or per-run timestamps. A retry has its own before/after
/// observations so an earlier interval is never counted twice.
struct SpaceLedger: Codable, Equatable {
    var month: Date?
    var monthly: Int64 = 0
    var total: Int64 = 0
    var samples = 0

    mutating func record(before: Int64, after: Int64, at date: Date = Date(), calendar: Calendar = .current) {
        guard before >= 0, after >= 0, let start = calendar.dateInterval(of: .month, for: date)?.start else { return }
        if start != month { month = start; monthly = 0 }
        let delta = after - before
        monthly += delta
        total += delta
        samples += 1
    }
}

struct HistorySpaceReport: View {
    let store: HistoryStore

    private func amount(_ value: Int64) -> String {
        (value > 0 ? "+" : value < 0 ? "−" : "") + RecordText.bytes(abs(value))
    }

    var body: some View {
        let ledger = store.ledger
        let month = Calendar.current.dateInterval(of: .month, for: Date())?.start
        let pending = store.runs.flatMap(\.items).filter(store.canPutBack).reduce(Int64(0)) { $0 + $1.bytes }
        VStack(alignment: .leading, spacing: 7) {
            if ledger.samples > 0 {
                Text(L("시동 디스크 여유 공간 변화", "Startup disk free space change")).font(.headline)
                HStack(spacing: 20) {
                    Text(L("이번 달 ", "This month ") + amount(month == ledger.month ? ledger.monthly : 0))
                    Text(L("측정 시작 이후 ", "Since tracking began ") + amount(ledger.total))
                }.font(.title3.monospacedDigit().weight(.medium))
                Text(L("점검과 정리 전후에 측정한 차이의 합계예요. 다른 앱의 쓰기와 시스템 변화도 포함돼요.",
                       "Sum of changes during Checkup and Cleanup, including other apps and system activity."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(L("최근 30일 · 복원 가능한 휴지통 항목 ", "Last 30 days · Restorable in Trash ") + RecordText.bytes(pending))
                .font(.callout)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}
