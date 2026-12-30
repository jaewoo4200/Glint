// Adapted from skjing123-sketch/Effi v0.1.1 · EffiApp.swift (used with permission).
import SwiftUI
import AppKit
import GlintAutomationCore

extension Color {
    static let ocean = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.39, green: 0.75, blue: 1, alpha: 1)
            : NSColor(srgbRed: 0.09, green: 0.38, blue: 0.84, alpha: 1)
    })
    static let aquaGreen = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.31, green: 0.88, blue: 0.75, alpha: 1)
            : NSColor(srgbRed: 0.01, green: 0.52, blue: 0.45, alpha: 1)
    })
    static let surface = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.147, green: 0.154, blue: 0.18, alpha: 1) : .white
    })
    static let canvas = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.1, green: 0.11, blue: 0.135, alpha: 1)
            : NSColor(srgbRed: 0.967, green: 0.974, blue: 0.985, alpha: 1)
    })
}

struct Dashboard: View {
    var inline = false
    @EnvironmentObject var model: AutomationModel
    @AppStorage("privacy.sharing") private var sharing = false
    var body: some View {
        if sharing {
            Label(automationText("화면 공유 중 자동화 정보 가림", "Automation hidden while sharing"), systemImage: "eye.slash")
                .frame(minWidth: 460, minHeight: 300)
        } else { dashboard }
    }
    private var dashboard: some View {
        HStack(spacing: 0) {
            if !inline { Sidebar().frame(width: 195); Divider() }
            VStack(spacing: 0) {
                if inline {
                    Picker(automationText("자동화", "Automation"), selection: $model.screen) {
                        ForEach(Screen.allCases) { screen in Text(screen.title).tag(screen) }
                    }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 24).padding(.top, 14)
                }
                HStack {
                    Text(model.screen == .home ? automationText("Mac 현황", "Mac overview") : model.screen.title)
                        .font(.system(size: 25, weight: .bold))
                    Spacer()
                    if inline {
                        Button(model.paused ? automationText("재개", "Resume") : automationText("일시 정지", "Pause")) { model.togglePause() }
                            .buttonStyle(.glass)
                    }
                    if let busy = model.busy {
                        Button(model.stopping ? automationText("중지 중", "Stopping") : automationText("중지", "Stop")) { model.stop() }
                            .disabled(model.stopping)
                        ProgressView().controlSize(.small)
                        Text(busy).foregroundStyle(.secondary)
                    } else if let checked = model.checkedAt {
                        Text(automationText("마지막 점검 ", "Last checked ") + checked.formatted(date: .omitted, time: .shortened))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Button(action: model.refresh) { Image(systemName: "arrow.clockwise") }
                        .keyboardShortcut("r", modifiers: .command)
                        .buttonStyle(.bordered).disabled(model.busy != nil)
                        .help(automationText("새로고침 (⌘R)", "Refresh (⌘R)")).accessibilityLabel(automationText("새로고침", "Refresh"))
                }
                .padding(.horizontal, 29).padding(.top, 16).padding(.bottom, 19)
                if model.preferences.paused {
                    HStack {
                        Image(systemName: "pause.circle.fill")
                        Text(automationText("자동 작업이 일시 정지되었습니다. 수동 작업은 계속 사용할 수 있습니다.", "Automation is paused. Manual actions are still available."))
                        Spacer()
                        Button(automationText("재개", "Resume")) { model.preferences.paused = false }
                    }
                    .font(.callout).padding(12).background(.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 29).padding(.bottom, 15)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch model.screen {
                        case .home:
                            if !model.hasRules {
                                Label(automationText("먼저 설정에서 허용할 작업과 폴더를 선택하세요. 기본값은 수동입니다.", "Choose allowed actions and folders in Settings. Automation starts in manual mode."), systemImage: "hand.raised")
                                    .font(.callout).foregroundStyle(.secondary)
                            } else if !model.paused, let date = model.nextCheck, date > Date() {
                                Label(automationText("다음 확인 예정 ", "Next check scheduled for ") + date.formatted(date: .omitted, time: .shortened), systemImage: "clock")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            HomeView()
                        case .apps: AppsView()
                        case .sort: SortView()
                        case .space: SpaceView()
                        case .history: HistoryView()
                        case .settings: SettingsView()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 29).padding(.top, 1).padding(.bottom, 30)
                    .disabled(model.busy != nil)
                }.id(model.screen)
                if let event = model.feedback, model.screen != .history && model.screen != .home {
                    HStack(spacing: 10) {
                        Image(systemName: event.warning ? "exclamationmark.triangle" : "checkmark.circle")
                            .foregroundStyle(event.warning ? Color.orange : Color.aquaGreen)
                        Text(event.title).fontWeight(.medium)
                        Text(event.detail).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Spacer()
                        Button(automationText("기록 보기", "View activity")) { model.screen = .history }.buttonStyle(.borderless)
                    }
                    .font(.callout).padding(.horizontal, 29).padding(.vertical, 12)
                    .background(.regularMaterial)
                }
            }
            .background { if !inline { Color.canvas.ignoresSafeArea() } }
        }
        .tint(inline ? nil : .ocean)
        .alert(item: $model.notice) { notice in
            Alert(title: Text(notice.title), message: Text(notice.text), dismissButton: .default(Text(automationText("확인", "OK"))))
        }
    }
}

private struct Sidebar: View {
    @EnvironmentObject var model: AutomationModel

    private func link(_ screen: Screen) -> some View {
        let selected = model.screen == screen
        return Button {
            model.screen = screen
        } label: {
            HStack(spacing: 12) {
                Image(systemName: screen.icon).font(.system(size: 15, weight: .medium))
                    .frame(width: 20)
                Text(screen.title).font(.system(size: 14, weight: selected ? .semibold : .regular))
                Spacer()
            }
            .padding(.horizontal, 13).frame(height: 38)
            .foregroundStyle(selected ? Color.ocean : Color.primary.opacity(0.82))
            .background(selected ? Color.ocean.opacity(0.115) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 39, height: 39)
                Text(automationText("자동화", "Automation")).font(.system(size: 22, weight: .bold, design: .rounded))
            }.padding(.leading, 5).padding(.bottom, 24)
            link(.home)
            link(.apps)
            link(.sort)
            link(.space)
            Divider().padding(.vertical, 11).padding(.horizontal, 9)
            link(.history)
            link(.settings)
            Spacer()
            HStack {
                Circle().fill(model.preferences.paused ? .orange : Color.aquaGreen).frame(width: 7, height: 7)
                Text(model.preferences.paused ? automationText("자동 작업 일시 정지", "Pause automation") : model.hasRules ? automationText("자동화 켜짐", "Automation on") : automationText("수동 모드", "Manual mode")).font(.callout.weight(.medium))
                Spacer()
                Button { model.togglePause() } label: {
                    Image(systemName: model.preferences.paused ? "play.circle" : "pause.circle")
                        .font(.system(size: 18))
                }
                .buttonStyle(.borderless).help(model.preferences.paused ? automationText("자동 작업 재개", "Resume automation") : automationText("자동 작업 일시 정지", "Pause automation"))
            }.padding(.horizontal, 10).padding(.bottom, 7)
            Text(automationText("창을 닫아도 계속하려면 Glint 설정에서 메뉴 막대를 켜세요.", "Enable the menu bar in Glint Settings to keep running after the window closes."))
                .font(.caption).foregroundStyle(.secondary).lineSpacing(3).padding(.horizontal, 10)
        }
        .padding(.horizontal, 14).padding(.top, 19).padding(.bottom, 24)
        .background(.regularMaterial)
    }
}

struct Panel<Content: View>: View {
    var inset: CGFloat = 20
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 14, content: content)
            .padding(inset).frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(Color.primary.opacity(0.075), lineWidth: 1))
    }
}

struct Symbol: View {
    let icon: String
    var color = Color.ocean
    var body: some View {
        Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(color)
            .frame(width: 34, height: 34).background(color.opacity(0.105), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
    }
}

struct Head: View {
    let title: String
    var body: some View { Text(title).font(.system(size: 16, weight: .semibold)) }
}

struct Note: View {
    let text: String
    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }
}

struct Badge: View {
    let title: String
    var color = Color.ocean
    var body: some View {
        Text(title).font(.caption.weight(.medium)).foregroundStyle(color).padding(.horizontal, 8)
            .padding(.vertical, 4).background(color.opacity(0.10), in: Capsule()).fixedSize()
    }
}

struct Empty: View {
    let icon: String
    let title: String
    let hint: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 24, weight: .light)).foregroundStyle(.secondary)
                .padding(.bottom, 3)
            Text(title).fontWeight(.medium)
            Note(text: hint).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity).padding(.vertical, 20)
    }
}

struct Reveal: View {
    let url: URL
    var body: some View {
        Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
            Image(systemName: "magnifyingglass").frame(width: 18, height: 18)
        }.buttonStyle(.borderless).help(automationText("Finder에서 보기", "Show in Finder")).accessibilityLabel(automationText("Finder에서 보기", "Show in Finder"))
    }
}
