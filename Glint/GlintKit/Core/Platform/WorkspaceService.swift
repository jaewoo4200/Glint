// GlintCore platform · WorkspaceService: the live WorkspaceActions on NSWorkspace / NSOpenPanel / QLPreviewPanel.
// The protocol is Foundation-only and nonisolated; every AppKit call here hops to the main actor explicitly.
import AppKit
import Foundation
import QuickLookUI

public struct WorkspaceService: WorkspaceActions {
    public init() {}

    public func openFullDiskAccessSettings() async -> Bool {
        await Self.openFirst(SystemSettingsLink.fullDiskAccess)
    }

    public func openLoginItemsSettings() async -> Bool {
        await Self.openFirst(SystemSettingsLink.loginItems)
    }

    public func openNotificationSettings() async -> Bool {
        await Self.openFirst(SystemSettingsLink.notifications(bundleID: Bundle.main.bundleIdentifier))
    }

    public func relaunch() async {
        await Self.relaunchOnMain()
    }

    public func revealInFinder(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    public func chooseFolder() async -> URL? {
        await Self.chooseFolderOnMain()
    }

    public func quickLook(_ urls: [URL]) async {
        await QuickLookPresenter.show(urls)
    }

    // MARK: Main actor

    /// Tries each System Settings URL in order; true when one opened.
    @MainActor
    static func openFirst(_ links: [String]) -> Bool {
        for link in links {
            guard let url = URL(string: link) else { continue }
            if NSWorkspace.shared.open(url) { return true }
            Log.permissions.notice("System Settings link did not open: \(link, privacy: .private)")
        }
        return false
    }

    /// Full Disk Access only applies to a new process: start a second instance of this bundle, then quit once it is
    /// running. Never from a test process, and never when the main bundle is not an .app (nothing to relaunch).
    @MainActor
    static func relaunchOnMain() async {
        guard !EngineEnvironment.isRunningTests else {
            Log.app.notice("relaunch skipped in a test process")
            return
        }
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "app" else {
            Log.app.error("relaunch skipped: \(bundleURL.path(percentEncoded: false), privacy: .private) is not an app bundle")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration)
            NSApplication.shared.terminate(nil)
        } catch {
            Log.app.error("relaunch failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// Directories only, one at a time; nil on cancel. The URL is only ever a scan target: SafetyPolicy never turns
    /// a picked folder into a deletion root by itself.
    @MainActor
    static func chooseFolderOnMain() async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.resolvesAliases = true
        let response = await withCheckedContinuation { (continuation: CheckedContinuation<NSApplication.ModalResponse, Never>) in
            panel.begin { continuation.resume(returning: $0) }
        }
        return response == .OK ? panel.url : nil
    }
}

/// QLPreviewPanel holds its data source weakly: the source lives here for as long as the panel shows its items.
@MainActor
enum QuickLookPresenter {
    private static let source = QuickLookSource()

    static func show(_ urls: [URL]) {
        guard let panel = QLPreviewPanel.shared() else { return }
        guard !urls.isEmpty else {
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        source.urls = urls
        panel.dataSource = source
        panel.currentPreviewItemIndex = 0
        panel.reloadData()
        if !panel.isVisible { panel.makeKeyAndOrderFront(nil) }
    }
}

@MainActor
final class QuickLookSource: NSObject, QLPreviewPanelDataSource {
    var urls: [URL] = []

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        urls.indices.contains(index) ? urls[index] as NSURL : nil
    }
}
