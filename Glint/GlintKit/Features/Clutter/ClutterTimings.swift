import GlintCore
import SwiftUI

extension ClutterStore {
    var scanPauseAction: GlintBarAction {
        GlintBarAction(title: paused ? L("계속", "Resume") : L("일시 정지", "Pause"),
                       symbol: paused ? "play.fill" : "pause.fill") { self.togglePause() }
    }
}

struct ClutterTimings: View {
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
                        Text(folder).lineLimit(1).truncationMode(.middle)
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
