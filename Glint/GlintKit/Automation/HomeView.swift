// Adapted from skjing123-sketch/Effi v0.1.1 · HomeView.swift (used with permission).
import SwiftUI
import GlintAutomationCore

struct HomeView: View {
    @EnvironmentObject var model: AutomationModel

    private var idle: Int { model.idleApps.count }
    private var total: Int { model.apps.count }
    private var prefs: Preferences { model.preferences }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Panel {
                HStack {
                    Head(title: automationText("앱 사용 현황", "App activity"))
                    Spacer()
                    show(.apps)
                }
                HStack(spacing: 22) {
                    ZStack {
                        Circle().stroke(Color.ocean.opacity(0.10), lineWidth: 11)
                        if total > 0 {
                            Circle().trim(from: 0, to: 1 - Double(idle) / Double(total))
                                .stroke(AngularGradient(colors: [.ocean, .cyan, .ocean], center: .center),
                                        style: StrokeStyle(lineWidth: 11, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            if idle > 0 {
                                Circle().trim(from: 1 - Double(idle) / Double(total), to: 1)
                                    .stroke(Color.orange, lineWidth: 11).rotationEffect(.degrees(-90))
                            }
                        }
                        VStack(spacing: 1) {
                            Text("\(total)").font(.system(size: 33, weight: .semibold, design: .rounded))
                            Text(automationText("관찰 중", "Monitoring")).font(.caption).foregroundStyle(.secondary)
                        }
                    }.frame(width: 112, height: 112).padding(.leading, 8)
                    VStack(spacing: 13) {
                        count(automationText("기준 미만", "Below threshold"), value: total - idle, color: .ocean)
                        count(automationText("유휴 앱", "Idle apps"), value: idle, color: .orange)
                        Divider()
                        count(automationText("연결 문서", "Connected documents"), value: model.docs.count, color: .aquaGreen)
                    }
                }.frame(height: 142)
                Note(text: automationText("유휴 기준은 마지막 사용 후 \(duration(prefs.idleMinutes))입니다.", "Idle after \(duration(prefs.idleMinutes)) of inactivity."))
            }
            Panel {
                HStack {
                    Head(title: automationText("자동화", "Automation"))
                    Spacer()
                    show(.settings)
                }
                VStack(spacing: 12) {
                    rule(automationText("자동 저장", "Auto-save"), icon: "square.and.arrow.down", enabled: prefs.autoSave, target: .settings)
                    rule(automationText("유휴 항목 종료", "Close idle items"), icon: "moon", enabled: prefs.autoClose, target: .settings)
                    rule(automationText("파일 분류", "Organize files"), icon: "folder", enabled: prefs.autoSort, target: .sort)
                }.frame(height: 142)
                Note(text: prefs.connected.isEmpty ? automationText("앱과 문서에서 사용할 앱을 연결하세요.", "Connect apps in Apps & Documents.") : automationText("문서 앱 \(prefs.connected.count)개를 연결했습니다.", "\(prefs.connected.count) document apps connected."))
            }
        }
        HStack(spacing: 16) {
            shortcut(.sort, icon: "folder.fill", color: .ocean,
                     title: automationText("파일 분류", "Organize files"), hint: prefs.root == nil ? automationText("분류할 폴더 선택", "Choose folder to organize") : automationText("이동 가능 \(model.files.count)개", "\(model.files.count) ready to move"))
            shortcut(.space, icon: "internaldrive.fill", color: .aquaGreen,
                     title: automationText("저장 공간", "Storage"), hint: model.cacheChecked == nil ? automationText("설치 파일과 캐시 확인", "Check installers and caches") : automationText("정리 가능 캐시 \(bytes(model.cacheBytes))", "Eligible cache · \(bytes(model.cacheBytes))"))
        }
        Panel {
            HStack {
                Head(title: automationText("최근 활동", "Recent activity"))
                Spacer()
                show(.history)
            }
            if model.events.isEmpty {
                Empty(icon: "clock.badge.checkmark", title: automationText("아직 실행한 작업이 없습니다", "No actions yet"),
                      hint: automationText("저장, 종료 요청, 파일 이동과 보류된 작업이 여기에 표시됩니다.", "Saves, quit requests, moves and deferred actions appear here."))
            } else {
                ForEach(model.events.prefix(3)) { event in EventRow(event: event) }
            }
        }
    }

    private func count(_ name: String, value: Int, color: Color) -> some View {
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(name).foregroundStyle(.secondary).fixedSize()
            Spacer(minLength: 6)
            Text("\(value)").fontWeight(.semibold).monospacedDigit()
        }
    }

    private func rule(_ name: String, icon: String, enabled: Bool, target: Screen) -> some View {
        Button { model.screen = target } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 22).foregroundStyle(.secondary)
                Text(name)
                Spacer()
                Badge(title: enabled ? (prefs.paused ? automationText("정지", "Paused") : automationText("켬", "On")) : automationText("끔", "Off"),
                      color: enabled ? (prefs.paused ? .orange : .aquaGreen) : .secondary)
            }.frame(height: 31).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func show(_ target: Screen) -> some View {
        Button { model.screen = target } label: {
            HStack(spacing: 4) {
                Text(target == .settings ? automationText("설정", "Settings") : automationText("전체 보기", "Show All"))
                Image(systemName: "chevron.right").font(.caption2.bold())
            }.font(.callout).foregroundStyle(Color.ocean)
        }.buttonStyle(.plain)
    }

    private func shortcut(_ target: Screen, icon: String, color: Color, title: String, hint: String) -> some View {
        Button {
            model.screen = target
        } label: {
            Panel(inset: 17) {
                HStack(spacing: 11) {
                    Symbol(icon: icon, color: color)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).fontWeight(.semibold)
                        Note(text: hint)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }
        }.buttonStyle(.plain)
    }
}

struct EventRow: View {
    let event: Event
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: event.warning ? "exclamationmark.triangle" : "checkmark.circle")
                .foregroundStyle(event.warning ? Color.orange : Color.aquaGreen).font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text(event.title).fontWeight(.medium)
                Note(text: event.detail)
            }
            Spacer()
            Text(event.date, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct HistoryView: View {
    @EnvironmentObject var model: AutomationModel
    @State private var confirm = false
    var body: some View {
        HStack {
            Note(text: automationText("최근 120건만 이 Mac에 보관합니다. 기록을 지워도 파일 이동 취소 정보는 유지됩니다.", "Only the last 120 events are stored on this Mac. Clearing them preserves undo information."))
            Spacer()
            Button(automationText("기록 지우기", "Clear Activity")) { confirm = true }.disabled(model.events.isEmpty)
        }
        .alert(automationText("활동 기록을 지울까요?", "Clear activity history?"), isPresented: $confirm) {
            Button(automationText("취소", "Cancel"), role: .cancel) {}
            Button(automationText("지우기", "Clear"), role: .destructive) { model.events = [] }
        }
        Panel {
            if model.events.isEmpty {
                Empty(icon: "clock", title: automationText("활동 기록이 없습니다", "No activity"), hint: automationText("자동 작업과 수동 작업 결과가 여기에 표시됩니다.", "Results of manual and automatic actions appear here."))
            } else {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(model.events) { event in
                        EventRow(event: event)
                        if event.id != model.events.last?.id { Divider() }
                    }
                }
            }
        }
    }
}
