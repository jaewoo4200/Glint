import GlintCore
import SwiftUI

extension ClutterStore {
    var walkLabel: String {
        if paused { return L("일시 정지됨", "Paused") }
        if let value = estimatedWalkSeconds {
            return L("탐색 약 \(value)초 남음", "About \(value)s left to walk")
        }
        guard let progress else { return L("검사 준비 중", "Preparing scan") }
        switch progress.phase {
        case .walking: return liveRate ?? L("폴더 확인 중", "Checking folders")
        case .hashing: return L("중복 파일 확인 중", "Verifying duplicates")
        case .comparingImages: return L("사진 비교 중", "Comparing photos")
        case .done: return L("결과 정리 중", "Preparing results")
        }
    }
    var scanPauseAction: GlintBarAction {
        GlintBarAction(title: paused ? L("계속", "Resume") : L("일시 정지", "Pause"),
                       symbol: paused ? "play.fill" : "pause.fill") { self.togglePause() }
    }
}

struct ClutterTimings: View {
    @AppStorage("privacy.hidePaths") private var maskPaths = false
    @AppStorage("privacy.sharing") private var sharing = false
    private var hidePaths: Bool { maskPaths || sharing }
    let session: ClutterSession
    @State private var showing = false
    var body: some View {
        Button { showing.toggle() } label: {
            Label(L("검사 통계", "Scan details"), systemImage: "timer")
        }.buttonStyle(.glass).controlSize(.small)
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("폴더 탐색 시간", "Folder traversal time")).font(.headline)
                ForEach(session.slowFolders, id: \.0) { folder, seconds in
                    HStack {
                        Text(hidePaths ? "•••" : folder).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(String(format: "%.2f s", seconds)).monospacedDigit()
                    }
                }
                Divider()
                Text(L("재사용한 해시 \(session.reused)개", "Reused \(session.reused) digests"))
                Text(L("상위 5개 폴더 · 내용 비교 제외 · 일시 정지 포함", "Top five folders · excludes content checks · includes pauses"))
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(18).frame(width: 310)
        }
    }
}
