import GlintCore
import SwiftUI

struct GrowthButton: View {
    let store: SpaceMapStore
    let growth: SpaceGrowth
    @State private var open = false
    @State private var groups = true
    @State private var replace = false

    var body: some View {
        Button { open = true } label: {
            Label(L("용량 변화", "Growth"), systemImage: "chart.line.uptrend.xyaxis")
        }
        .help(L("저장 공간 증가 원인 분석", "Compare storage changes"))
        .sheet(isPresented: $open) {
            VStack(alignment: .leading, spacing: 16) {
                Text(L("저장 공간 변화", "Storage changes")).font(.title2.bold())
                Text(store.mapTitle).lineLimit(1).truncationMode(.middle)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let old = store.baseline {
                            Text(L("기준일 ", "Baseline ") + old.date.formatted() + " → " + growth.snapshot.date.formatted())
                            if growth.comparable(to: old) {
                                comparison(old)
                            } else {
                                Text(L("같은 디스크와 폴더를 같은 접근 권한으로 다시 스캔하세요. 다른 위치나 이전 시점과는 비교하지 않아요.",
                                       "Rescan the same disk and folder with the same access. Different locations and earlier scans cannot be compared."))
                            }
                        } else {
                            Text(L("지금 스캔을 기준으로 저장하고 나중에 같은 위치를 다시 스캔하면 어디가 얼마나 커졌는지 볼 수 있어요.",
                                   "Save this scan and scan the same location later to see what grew."))
                        }
                        Divider()
                        Text(L("이 Mac에 기준 한 개만 저장해요. 날짜, 크기, 분류, 누락 건수와 해시로 변환한 식별자만 남겨요. 파일 이름과 경로 원문은 저장하지 않아요.",
                               "One local baseline stores dates, sizes, categories, issue counts and hashed identifiers. Original names and paths are excluded."))
                            .foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    if store.baseline != nil {
                        Button(L("기준 지우기", "Clear baseline")) { store.forgetBaseline() }
                    }
                    Spacer()
                    Button(L("이 스캔을 기준으로", "Use this scan")) {
                        if store.baseline == nil { store.saveBaseline() } else { replace = true }
                    }.disabled(store.baseline == growth.snapshot)
                    Button(L("닫기", "Close")) { open = false }.keyboardShortcut(.cancelAction)
                }
            }.padding(24).frame(width: 530, height: 460)
                .confirmationDialog(L("이전 기준을 교체할까요?", "Replace the saved baseline?"), isPresented: $replace) {
                    Button(L("교체", "Replace")) { store.saveBaseline() }
                }
        }
    }

    private func comparison(_ old: SpaceGrowth.Snapshot) -> some View {
        let delta = growth.snapshot.bytes - old.bytes
        let rows = growth.changes(since: old, groups: groups)
        return VStack(alignment: .leading, spacing: 10) {
            Text(L("스캔한 항목 합계 ", "Scanned total ") + signed(delta)).font(.title3.bold())
            if let top = rows.filter({ $0.bytes > 0 }).max(by: { $0.bytes < $1.bytes }) {
                let name = groups ? title(top.name) : top.name
                Text(L("가장 많이 늘어난 항목 · ", "Largest increase · ") + name + "  " + signed(top.bytes))
                    .font(.callout.weight(.medium)).lineLimit(2).truncationMode(.middle)
                if groups {
                    Text(advice(top.name)).font(.caption).foregroundStyle(.secondary)
                }
            }
            if old.issues + growth.snapshot.issues > 0 {
                Label(L("누락 가능성 · \(old.issues) → \(growth.snapshot.issues)건. 접근 범위가 바뀌면 차이가 생겨요.",
                        "Scan issues \(old.issues) → \(growth.snapshot.issues). Coverage changes affect totals."),
                      systemImage: "exclamationmark.triangle")
            }
            Picker(L("분석 기준", "Group by"), selection: $groups) {
                Text(L("종류별", "Category")).tag(true)
                Text(L("폴더별", "Folder")).tag(false)
            }.pickerStyle(.segmented)
            if rows.isEmpty { Text(L("비교 가능한 변동이 없어요.", "No comparable changes.")) }
            ForEach(rows) { row in
                HStack {
                    Text(groups ? title(row.name) : row.name).lineLimit(2).truncationMode(.middle)
                    Spacer()
                    Text(signed(row.bytes)).monospacedDigit().bold()
                        .foregroundStyle(row.bytes > 0 ? Color.orange : Color.secondary)
                }.accessibilityElement(children: .combine)
            }
            Text(groups
                 ? L("폴더 이름으로 추정한 분류예요. 실제 디스크 여유 공간 변화와 다를 수 있어요.",
                     "Categories are inferred from folder names. Free-space changes may differ.")
                 : L("두 스캔 모두에서 상위 64개에 든 바로 아래 폴더만 비교해요. 새 폴더와 삭제한 폴더는 합계에만 반영돼요.",
                     "Only direct folders in both top 64 lists are compared. New and missing folders affect totals only."))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func signed(_ bytes: ByteCount) -> String {
        (bytes > 0 ? "+" : bytes < 0 ? "−" : "") + CleanupFormat.bytes(abs(bytes))
    }

    private func advice(_ category: String) -> String {
        switch category {
        case "Trash": L("복원할 항목이 있는지 정리 기록을 먼저 확인하세요.", "Check History for items to restore before emptying Trash.")
        case "Caches": L("정리에서 다시 만들 수 있는 캐시만 검토하세요.", "Review only rebuildable caches in Cleanup.")
        case "Downloads": L("잡동사니에서 중복 파일과 오래된 설치 파일을 확인하세요.", "Review duplicates and old installers in Clutter.")
        case "AI": L("사용하지 않는 모델인지 해당 앱에서 확인하세요.", "Check for unused models in the app that manages them.")
        default: L("폴더별 보기에서 증가한 위치와 내용을 먼저 확인하세요.", "Inspect the growing folders before removing anything.")
        }
    }

    private func title(_ name: String) -> String {
        switch name {
        case "Trash": L("휴지통", name)
        case "Downloads": L("다운로드", name)
        case "Caches": L("캐시", name)
        case "Other": L("기타", name)
        case "AI": L("AI 모델 및 관련 파일", "AI models & data")
        default: name
        }
    }
}
