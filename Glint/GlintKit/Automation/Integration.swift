import SwiftUI

public struct AutomationDashboard: View {
    @ObservedObject private var model: AutomationModel
    public init(model: AutomationModel) { self.model = model }

    public var body: some View {
        Dashboard()
            .environmentObject(model)
            .onAppear {
                model.panelVisible = true
                model.start()
                if model.busy == nil { model.refresh() }
            }
            .onDisappear { model.panelVisible = false }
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
                Label("자동화", systemImage: "bolt.circle")
            }
            Spacer()
            Button(model.preferences.paused ? "자동 작업 재개" : "자동 작업 일시 정지") {
                model.preferences.paused.toggle()
            }
        }
        .buttonStyle(.borderless)
    }
}
