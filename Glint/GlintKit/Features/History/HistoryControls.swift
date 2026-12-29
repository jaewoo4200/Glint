import SwiftUI

struct HistoryControls: View {
    @Bindable var store: HistoryStore
    @State private var days = 0
    @State private var confirm = false
    @State private var batch: [HistoryStore.Item] = []

    var body: some View {
        let eligible = store.matches.flatMap(\.items).filter(store.canPutBack)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField(L("이름, 경로 또는 모듈 검색", "Search name, path or module"), text: $store.search)
                    .textFieldStyle(.roundedBorder)
                Menu(store.retention == 0 ? L("로그 보관", "Keep logs") : L("로그 \(store.retention)일", "Logs · \(store.retention)d")) {
                    Button(L("기한 없음", "Indefinitely")) { Task { await store.setRetention(0) } }
                    ForEach([30, 90, 365], id: \.self) { n in
                        Button(L("\(n)일", "\(n) days")) { days = n; confirm = true }
                    }
                }.fixedSize()
                .confirmationDialog(L("오래된 로그를 영구 삭제할까요?", "Permanently expire old logs?"), isPresented: $confirm) {
                    Button(L("보관 기간 적용", "Apply retention"), role: .destructive) { Task { await store.setRetention(days) } }
                } message: {
                    Text(L("기록을 열 때 \(days)일이 완전히 지난 월별 로그만 삭제해요. 손상되거나 중단된 기록은 보존해요. 화면에는 최근 30일만 표시해요.",
                           "When History opens, remove whole months older than \(days) days. Damaged and interrupted logs are retained. History shows 30 days."))
                }
                Button(L("모두 복원 (\(eligible.count))", "Restore all (\(eligible.count))")) { batch = eligible }
                    .disabled(eligible.isEmpty || !store.restoring.isEmpty)
                    .confirmationDialog(L("검색 범위 전체에서 \(batch.count)개를 원래 위치로 복원할까요?", "Restore all \(batch.count) matching items to their original locations?"),
                        isPresented: Binding(get: { !batch.isEmpty }, set: { if !$0 { batch = [] } }),
                        titleVisibility: .visible, presenting: batch) { items in
                        Button(L("복원", "Restore")) { Task { await store.restoreBatch(items) } }
                    } message: { _ in
                        Text(L("접힌 항목도 포함해요. 같은 이름의 파일은 덮어쓰지 않아요.", "Includes collapsed rows. Existing files are never overwritten."))
                    }
            }.disabled(store.restoringBatch)
            if store.incomplete {
                Label(L("30일치 기록을 확인할 수 없어 휴지통 비우기를 막았어요.", "Trash emptying blocked. 30 days of history could not be verified."),
                      systemImage: "shield.fill").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
