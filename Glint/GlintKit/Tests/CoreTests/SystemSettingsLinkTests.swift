import Foundation
import GlintCore
import Testing

/// The System Settings links the workspace service opens. Pure strings: nothing is opened here.
@Suite("System Settings links")
struct SystemSettingsLinkTests {
    @Test("the notifications link opens the app's own page when the bundle has an identifier")
    func notificationsLinkCarriesTheBundleIdentifier() {
        // Arrange
        let bundleID = "com.example.glint"

        // Act
        let links = SystemSettingsLink.notifications(bundleID: bundleID)

        // Assert
        #expect(links == ["x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.example.glint"])
        #expect(links.allSatisfy { URL(string: $0) != nil })
    }

    @Test("without a bundle identifier the notifications link opens the pane itself")
    func notificationsLinkWithoutBundleIdentifierOpensThePane() {
        // Act
        let links = SystemSettingsLink.notifications(bundleID: nil)

        // Assert
        #expect(links == ["x-apple.systempreferences:com.apple.Notifications-Settings.extension"])
    }
}
