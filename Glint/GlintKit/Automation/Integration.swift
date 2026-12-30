import GlintAutomationCore
import SwiftUI

public struct AutomationDashboard: View {
    @ObservedObject private var model: AutomationModel
    @State private var panelID = UUID()
    private let inline: Bool
    public init(model: AutomationModel, inline: Bool = false) {
        self.model = model
        self.inline = inline
    }

    public var body: some View {
        Dashboard(inline: inline)
            .environmentObject(model)
            .onAppear {
                model.panels.insert(panelID)
                model.start()
                if model.busy == nil { model.refresh() }
            }
            .onDisappear { model.panels.remove(panelID) }
    }
}

public struct AutomationControls: View {
    @ObservedObject private var model: AutomationModel
    @Environment(\.openWindow) private var openWindow
    private let windowID: String

    public init(model: AutomationModel, windowID: String) {
        self.model = model
        self.windowID = windowID
    }

    public var body: some View {
        HStack {
            Button {
                openWindow(id: windowID)
                NSApp.activate()
            } label: {
                Label(automationText("자동화", "Automation"), systemImage: "bolt.circle")
            }
            Spacer()
            Button(model.preferences.paused ? automationText("자동 작업 재개", "Resume automation") : automationText("자동 작업 일시 정지", "Pause automation")) {
                model.togglePause()
            }
        }
        .buttonStyle(.borderless)
    }
}
