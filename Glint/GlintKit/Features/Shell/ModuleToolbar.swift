// GlintFeatures · ModuleToolbar: the slot a module screen fills with its own toolbar actions.
//
// Toolbar items declared inside a screen always land to the right of the shell's [기록][설정], while DESIGN.md §11
// wants module actions first. So a screen publishes its actions through the model and the shell draws the
// highlighted module's ahead of its own group. Use `AppModel.setToolbarActions(_:for:)` naming the screen's module
// (assign in `onAppear` / `onChange`, clear in `onDisappear`): a write for a module that is not highlighted comes from
// a screen that is leaving (its onDisappear or a late onChange can run after the next screen appeared: the module
// switch is a transition) and is dropped, so it never shows in, or wipes, the next screen's slot. A rescan action
// carries `AppModel.rescanSymbol` (arrow.clockwise): ⌘R 스캔 presses it on results screens.
import SwiftUI

struct ModuleToolbarAction: Identifiable {
    var id: String { title }
    var title: String
    var symbol: String
    var help: String?
    var isEnabled = true
    var action: () -> Void

    init(title: String, symbol: String, help: String? = nil, isEnabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.help = help
        self.isEnabled = isEnabled
        self.action = action
    }
}
