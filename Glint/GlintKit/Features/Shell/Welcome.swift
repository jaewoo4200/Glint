import SwiftUI
import GlintCore

struct Welcome: View {
    @Bindable var updates: ReleaseStore
    @State private var step = 0
    @Environment(\.dismiss) private var dismiss

    private var pages: [(symbol: String, title: String, body: String, tip: String)] {
        [
            ("magnifyingglass", L("Glint에 오신 걸 환영해요", "Welcome to Glint"),
             L("점검에서 스캔을 시작하세요. 공간을 많이 쓰는 항목을 찾고, 직접 검토한 뒤 정리할 수 있어요.",
               "Start a scan in Checkup. See what takes up space and review the results before cleaning."),
             L("스캔만으로는 파일을 삭제하지 않아요.", "Scanning alone never deletes files.")),
            ("checklist", L("남길 파일을 먼저 확인하세요", "Choose what to keep"),
             L("처음에는 복사한 테스트 파일로 시작해 보세요. 경로와 용량을 살펴보고, 잘 모르는 항목은 선택을 해제하세요.",
               "Try a copy of a test file first. Check each path and size. Deselect anything you don’t recognize."),
             L("전체 디스크 접근은 선택 사항이에요. 허용하지 않으면 일부 위치는 건너뛰어요.",
               "Full Disk Access is optional. Some locations are skipped without it.")),
            ("arrow.uturn.backward.circle", L("정리 후에도 확인하세요", "Know what you can undo"),
             L("휴지통으로 옮겨도 디스크 공간은 바로 늘지 않아요. 휴지통에 남아 있는 항목은 최근 30일의 기록에서 되돌릴 수 있어요.",
               "Moving files to Trash does not immediately free space. Restore eligible items from the last 30 days in History while they remain in Trash."),
             L("영구 삭제한 파일과 비운 휴지통은 되돌릴 수 없어요.",
               "Permanent deletion and emptying the Trash cannot be undone.")),
        ]
    }

    var body: some View {
        let page = pages[step]
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Image(systemName: page.symbol).font(.system(size: 36)).foregroundStyle(Color.accentColor)
                Spacer()
                Text("Glint · \(GlintRelease.current.label)").foregroundStyle(.secondary)
            }
            Text(page.title).font(.title.bold())
            Text(page.body).font(.body).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            Label(page.tip, systemImage: step == 2 ? "exclamationmark.triangle" : "info.circle")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack {
                ForEach(pages.indices, id: \.self) { i in
                    Capsule().fill(i == step ? Color.accentColor : Color.secondary.opacity(0.25))
                        .frame(width: i == step ? 23 : 8, height: 7)
                }
                Text("\(step + 1) / \(pages.count)").font(.caption.monospacedDigit())
                Spacer()
                if step > 0 { Button(L("이전", "Back")) { step -= 1 } }
                if step < pages.count - 1 {
                    Button(L("건너뛰기", "Skip")) { finish() }.keyboardShortcut(.cancelAction)
                    Button(L("다음", "Next")) { step += 1 }.keyboardShortcut(.defaultAction)
                } else {
                    Button(L("시작하기", "Get started")) { finish() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(30)
        .frame(width: 510, height: 340)
    }

    private func finish() {
        updates.finishGuide()
        dismiss()
    }
}

struct ReleaseSettings: View {
    @Bindable var updates: ReleaseStore
    @State private var replay = false

    var body: some View {
        Section("Glint · \(GlintRelease.current.label)") {
            Button(L("시작 안내 다시 보기", "Show welcome guide")) { replay = true }
                .sheet(isPresented: $replay) { Welcome(updates: updates) }
            Toggle(L("베타 및 RC 버전 포함", "Include betas and release candidates"), isOn: $updates.includeBeta)
                .disabled(updates.state == .checking)
            Toggle(L("하루 한 번 새 버전 확인", "Check for updates daily"), isOn: $updates.automatic)
                .onChange(of: updates.automatic) { _, enabled in
                    if enabled { Task { await updates.check() } }
                }
            Text(L("실행하거나 앱으로 돌아올 때 GitHub에서 선택한 채널을 확인해요. 파일 정보는 보내지 않아요. 설치는 직접 진행해요.",
                   "Glint checks the selected channel on GitHub on launch or return. It sends no file information. You install updates manually."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(L("지금 업데이트 확인", "Check for updates")) {
                    Task { await updates.check(manual: true) }
                }.disabled(updates.state == .checking)
                Spacer()
                switch updates.state {
                case .idle: EmptyView()
                case .checking: ProgressView().controlSize(.small)
                case .failed: Text(L("확인 실패 · 다시 시도해 주세요", "Check failed. Try again."))
                case .noStableRelease: Text(L("아직 정식판이 없어요", "No stable release yet"))
                case .current: Text(L("최신 버전이에요", "Up to date"))
                case .available(let release):
                    Link(L("\(release.label) 받기 ↗", "Get \(release.label) ↗"), destination: release.url)
                }
            }
            if case .available(let release) = updates.state, !release.preview.isEmpty {
                DisclosureGroup(L("변경 사항 미리 보기", "Preview changes")) {
                    Text(verbatim: release.preview).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            if updates.state == .failed {
                Text(L("인터넷 연결과 배포 페이지를 확인하세요.", "Check the internet connection and the releases page."))
            }
            Link(L("이전 버전과 설치 안내", "Previous versions & installation"), destination: URL(string: "https://github.com/jaewoo4200/Glint/releases")!)
            if let date = updates.checkedAt {
                Text(L("마지막 확인 ", "Last checked ") + date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct ReleaseBanner: View {
    let release: GlintRelease
    let dismiss: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            Link(destination: release.url) {
                Label(L("새 버전 \(release.label)", "Update \(release.label)"), systemImage: "arrow.down.circle")
                    .font(.callout.weight(.medium))
            }
            Spacer(minLength: 0)
            Button(action: dismiss) {
                Image(systemName: "xmark.circle.fill").accessibilityLabel(L("이 버전 알림 닫기", "Dismiss this update"))
            }.buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .padding(10).background(.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 10)
    }
}
