import GlintAutomation
import SwiftUI

public struct GlintAutomationWindow: View {
    public static let id = "glint-automation"
    private let model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        if model.mode == .live {
            AutomationDashboard(model: model.automation)
                .frame(minWidth: 930, minHeight: 640)
        }
    }
}
