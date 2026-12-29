// GlintFeatures · HelperStore: Glint's privileged helper as 설정 › 일반 › 관리자 작업 shows it (DECISIONS D8-1), one per
// app (AppModel.helper). The status is ServiceManagement's (through `Services.privileged`), read at launch and
// whenever Glint becomes active again: the approval happens in System Settings, so coming back is when it changes.
// `register()` ends in "waiting for approval" the first time and opens System Settings' Login Items right away.
import AppKit
import Foundation
import GlintCore
import Observation

@Observable
public final class HelperStore {
    public private(set) var status: HelperStatus = .notRegistered
    /// A register, unregister or ping is in flight (the buttons ignore taps meanwhile).
    public private(set) var isBusy = false
    /// The last 연결 확인's answer; cleared whenever the registration changes.
    public private(set) var lastPing: HelperReply.Outcome?

    @ObservationIgnored private let services: Services
    @ObservationIgnored private var activeObserver: (any NSObjectProtocol)?

    public init(services: Services) {
        self.services = services
    }

    /// Once per process: the first read and the app-activation re-read (AlertsStore's `didBecomeActive` moment).
    public func start() {
        guard activeObserver == nil else { return }
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.refresh() }
            }
        }
        Task { await refresh() }
    }

    public func refresh() async {
        let now = await services.privileged.status()
        if now != status { lastPing = nil }
        status = now
    }

    /// Registers the daemon; the first time macOS wants the user's switch, so System Settings opens at once.
    public func register() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        lastPing = nil
        status = await services.privileged.register()
        if status == .requiresApproval { await services.privileged.openApprovalSettings() }
    }

    public func openApprovalSettings() async {
        await services.privileged.openApprovalSettings()
    }

    public func unregister() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        lastPing = nil
        status = await services.privileged.unregister()
    }

    /// One `HelperRequest.ping` round trip (the daemon answers as root, or the reason it could not).
    public func ping() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        lastPing = await services.privileged.perform(.ping)
        status = await services.privileged.status()
    }
}
