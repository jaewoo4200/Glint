// GlintFeatures · AlertsStore: the two user notifications (research/DECISIONS.md D7-1) and the readings behind them,
// one per app (AppModel.alerts). It measures the start-up disk's free space and the user's Trash, and when a reading
// first crosses the user's threshold (설정 › 알림) it posts one notice; while the reading stays over, nothing more; once
// it is back under, the notice is withdrawn and the next crossing posts again. A switch turned off withdraws its kind.
// A Trash that cannot be read (no Full Disk Access) never notifies: the reading only says why (설정 › 알림, the menu
// bar's Trash well). Nothing is deleted from a notice: tapping one opens Glint on the matching screen (AppModel).
//
// When: once at launch (`start()`), whenever Glint becomes the active app, every 10 minutes, whenever a setting it
// reads changes, and when the menu bar window or 설정 › 알림 opens (`refresh()`). The Trash is sized at most once every
// 5 minutes (a large Trash takes seconds); `checkNow()` (설정 › 알림's 지금 확인) always measures both, and so does
// `trashChanged()` (a run moved items to the Trash or emptied it, or 기록 put one back: AppModel). There is no
// background mode: with no window and no menu bar extra Glint has quit.
import AppKit
import Foundation
import GlintCore
import Observation

@Observable
public final class AlertsStore {
    /// The start-up disk as the last check read it.
    public struct DiskReading: Equatable, Sendable {
        public var free: ByteCount
        public var total: ByteCount
        public var measuredAt: Date
    }

    public private(set) var diskReading: DiskReading?
    /// The user's Trash as last sized; nil until the first sizing lands.
    public private(set) var trashReading: TrashReading?
    /// The Trash is being sized right now (the menu bar's Trash well says "—" before the first reading).
    public private(set) var isMeasuringTrash = false
    public private(set) var authorization: UserNoticeAuthorization = .notDetermined
    /// The kinds posted because their reading crossed the threshold and not yet back under it.
    public private(set) var activeNotices: Set<UserNoticeKind> = []
    /// When the last check finished.
    public private(set) var lastCheckedAt: Date?

    /// The periodic check.
    static let checkInterval: Duration = .seconds(600)
    /// The Trash is sized no more often than this, except on 지금 확인.
    static let trashInterval: TimeInterval = 300
    /// The start-up disk (the same volume the sidebar footer reads).
    static let startupDiskURL = URL(filePath: "/")

    /// Called after a tapped notice was acknowledged: AppModel opens the matching screen.
    @ObservationIgnored var onActivation: ((UserNoticeKind) -> Void)?

    @ObservationIgnored private let services: Services
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var trashMeasuredAt: Date?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var checking = false
    /// A fresh Trash sizing was asked for while a pass was under way (which may have sized it before the change).
    @ObservationIgnored private var trashRecheck = false
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var activeObserver: (any NSObjectProtocol)?

    /// - Parameters:
    ///   - now: the clock checks are stamped with (tests pass the fake world's).
    ///   - sleep: the pause between periodic checks (tests script it); throwing ends the loop.
    public init(services: Services, settings: SettingsStore, now: @escaping () -> Date = Date.init,
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.services = services
        self.settings = settings
        self.now = now
        self.sleep = sleep
    }

    /// The thresholds and switches the rules read, as 설정 › 알림 holds them now.
    var currentSettings: AlertSettings {
        AlertSettings(lowSpaceOn: settings.lowSpaceAlerts, lowSpaceThresholdGB: settings.lowSpaceThresholdGB,
                      trashOn: settings.trashSizeAlerts, trashThresholdGB: settings.trashSizeThresholdGB)
    }

    // MARK: Lifecycle

    /// Once per process (later calls do nothing): the tapped-notice stream, the settings watch, the app-activation
    /// check and the 10-minute loop, whose first pass is the launch check.
    public func start() {
        guard !started else { return }
        started = true
        let activations = services.notices.activations()
        tasks.append(Task { [weak self] in
            for await kind in activations {
                self?.activated(kind)
            }
        })
        let settings = settings
        let changes = Observations {
            AlertSettings(lowSpaceOn: settings.lowSpaceAlerts, lowSpaceThresholdGB: settings.lowSpaceThresholdGB,
                          trashOn: settings.trashSizeAlerts, trashThresholdGB: settings.trashSizeThresholdGB)
        }
        tasks.append(Task { [weak self] in
            var last: AlertSettings?
            for await value in changes {
                // The first value is the launch state, which the loop's first pass checks.
                defer { last = value }
                guard let previous = last, previous != value else { continue }
                await self?.check(forceTrash: false)
            }
        })
        tasks.append(Task { [weak self, sleep] in
            while !Task.isCancelled {
                await self?.check(forceTrash: false)
                let process = ProcessInfo.processInfo
                let constrained = process.isLowPowerModeEnabled || process.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
                do { try await sleep(constrained ? Self.checkInterval * 2 : Self.checkInterval) } catch { return }
            }
        })
        // Whenever Glint becomes active again (the shell re-probes Full Disk Access at the same moment).
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.refresh() }
            }
        }
    }

    /// Ends the watches `start()` began (tests; the app keeps them for its lifetime).
    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
    }

    // MARK: Checks

    /// A check that sizes the Trash only if its reading is 5 minutes old or more (the menu bar window opening,
    /// 설정 › 알림 appearing, Glint becoming active).
    public func refresh() async {
        await check(forceTrash: false)
    }

    /// 설정 › 알림's 지금 확인: both readings fresh, then the rules.
    public func checkNow() async {
        await check(forceTrash: true)
    }

    /// The Trash changed (a run moved items there or emptied it, 기록 put one back): the reading is stale whatever its
    /// age, so it is taken again now (the menu bar's Trash well then says what the done screen said, §12.2).
    public func trashChanged() async {
        trashMeasuredAt = nil
        await check(forceTrash: true)
    }

    /// Shows the system prompt the first time; afterwards returns the stored answer. A newly allowed Mac is checked
    /// at once, so a reading already over its threshold notifies now.
    public func requestAuthorization() async {
        authorization = await services.notices.requestAuthorization()
        if authorization == .authorized { await check(forceTrash: false) }
    }

    /// The user saw the screen the notice pointed at: the delivered notice goes away, but the kind stays active, so
    /// it is not posted again until its reading has been back under the threshold.
    public func acknowledge(_ kind: UserNoticeKind) async {
        await services.notices.withdraw(kind)
    }

    private func activated(_ kind: UserNoticeKind) {
        Log.app.notice("alerts: notice opened \(kind.rawValue, privacy: .private)")
        Task { await acknowledge(kind) }
        onActivation?(kind)
    }

    /// One pass: read what is due, ask for permission when a switch is on and nobody has asked yet, apply the rules.
    /// A pass already running absorbs a second one (the timer and an activation can coincide); one that wants the
    /// Trash sized fresh makes the running pass size it again when it ends, since it may have read it before the
    /// change.
    private func check(forceTrash: Bool) async {
        guard !checking else {
            if forceTrash { trashRecheck = true }
            return
        }
        checking = true
        defer { checking = false }
        var force = forceTrash
        repeat {
            trashRecheck = false
            await pass(forceTrash: force)
            force = true
        } while trashRecheck
    }

    private func pass(forceTrash: Bool) async {
        if let usage = try? await services.volumes.usage(for: Self.startupDiskURL) {
            diskReading = DiskReading(free: usage.free, total: usage.total, measuredAt: now())
        } else {
            diskReading = nil
        }
        let due = trashMeasuredAt.map { now().timeIntervalSince($0) >= Self.trashInterval } ?? true
        if forceTrash || due {
            isMeasuringTrash = true
            let reading = await services.trash.userTrash()
            trashReading = reading
            trashMeasuredAt = now()
            isMeasuringTrash = false
        }

        let wanted = currentSettings
        authorization = await services.notices.authorization()
        if authorization == .notDetermined, wanted.lowSpaceOn || wanted.trashOn {
            authorization = await services.notices.requestAuthorization()
        }

        let outcome = AlertRules.evaluate(settings: wanted, diskFree: diskReading?.free, trash: trashReading,
                                          active: activeNotices, canPost: authorization == .authorized)
        for step in outcome.steps {
            switch step {
            case .post(let notice):
                Log.app.notice("alerts: post \(notice.kind.rawValue, privacy: .private)")
                await services.notices.post(notice)
            case .withdraw(let kind):
                Log.app.notice("alerts: withdraw \(kind.rawValue, privacy: .private)")
                await services.notices.withdraw(kind)
            }
        }
        if activeNotices != outcome.active { activeNotices = outcome.active }
        lastCheckedAt = now()
    }
}

// MARK: - Rules

/// 설정 › 알림 as the rules read it.
public struct AlertSettings: Equatable, Sendable {
    public var lowSpaceOn: Bool
    public var lowSpaceThresholdGB: Int
    public var trashOn: Bool
    public var trashThresholdGB: Int

    public init(lowSpaceOn: Bool, lowSpaceThresholdGB: Int, trashOn: Bool, trashThresholdGB: Int) {
        self.lowSpaceOn = lowSpaceOn
        self.lowSpaceThresholdGB = lowSpaceThresholdGB
        self.trashOn = trashOn
        self.trashThresholdGB = trashThresholdGB
    }
}

/// When to post and withdraw, as pure functions (AlertRulesTests). Thresholds are decimal gigabytes (10⁹ bytes, like
/// every byte count Glint writes). The menu bar window reads the same two conditions (MenuBarRules).
enum AlertRules {
    static let gigabyte: ByteCount = 1_000_000_000

    enum Step: Equatable {
        case post(UserNotice)
        case withdraw(UserNoticeKind)
    }

    /// Free space under the threshold.
    static func isLowSpace(free: ByteCount, thresholdGB: Int) -> Bool {
        free < ByteCount(thresholdGB) * gigabyte
    }

    /// A Trash over the threshold.
    static func isTrashOver(bytes: ByteCount, thresholdGB: Int) -> Bool {
        bytes > ByteCount(thresholdGB) * gigabyte
    }

    /// Whether `kind`'s reading is over its threshold; nil when it is not known (no reading, or a Trash that cannot
    /// be read): an unknown reading neither posts nor clears.
    static func isOver(_ kind: UserNoticeKind, settings: AlertSettings, diskFree: ByteCount?,
                       trash: TrashReading?) -> Bool? {
        switch kind {
        case .lowDiskSpace:
            return diskFree.map { isLowSpace(free: $0, thresholdGB: settings.lowSpaceThresholdGB) }
        case .trashSize:
            return trash?.bytes.map { isTrashOver(bytes: $0, thresholdGB: settings.trashThresholdGB) }
        }
    }

    static func isOn(_ kind: UserNoticeKind, _ settings: AlertSettings) -> Bool {
        switch kind {
        case .lowDiskSpace: settings.lowSpaceOn
        case .trashSize: settings.trashOn
        }
    }

    /// The steps for one check, and the active kinds after it. Per kind: switched off → withdraw an active one;
    /// over and not active → post (only when notices may be shown; otherwise it stays inactive, so allowing them
    /// later still notifies); over and active → nothing; back under and active → withdraw; unknown → nothing.
    static func evaluate(settings: AlertSettings, diskFree: ByteCount?, trash: TrashReading?,
                         active: Set<UserNoticeKind>, canPost: Bool) -> (steps: [Step], active: Set<UserNoticeKind>) {
        var steps: [Step] = []
        var next = active
        for kind in UserNoticeKind.allCases {
            let isActive = active.contains(kind)
            guard isOn(kind, settings) else {
                if isActive {
                    steps.append(.withdraw(kind))
                    next.remove(kind)
                }
                continue
            }
            switch isOver(kind, settings: settings, diskFree: diskFree, trash: trash) {
            case true?:
                if !isActive, canPost, let notice = notice(kind, diskFree: diskFree, trash: trash) {
                    steps.append(.post(notice))
                    next.insert(kind)
                }
            case false?:
                if isActive {
                    steps.append(.withdraw(kind))
                    next.remove(kind)
                }
            case nil:
                break
            }
        }
        return (steps, next)
    }

    /// The notice's words (DESIGN.md §12.1: 해요체, a space before the unit). It only says what was found and where
    /// to look; nothing is deleted from it.
    static func notice(_ kind: UserNoticeKind, diskFree: ByteCount?, trash: TrashReading?) -> UserNotice? {
        switch kind {
        case .lowDiskSpace:
            guard let free = diskFree else { return nil }
            return UserNotice(kind: .lowDiskSpace, title: L("여유 공간이 부족해요", "Low disk space"),
                              body: L("시동 디스크에 \(ByteCountText.text(free)) 남았어요. 정리에서 비울 수 있는 항목을 찾아 보세요.", "\(ByteCountText.text(free)) left on the startup disk. Find items to remove in Cleanup."))
        case .trashSize:
            guard let bytes = trash?.bytes else { return nil }
            // Every unit ends in "비" (GB, MB, TB, KB): 예요, never 이에요.
            return UserNotice(kind: .trashSize, title: L("휴지통이 \(ByteCountText.text(bytes))예요", "Trash contains \(ByteCountText.text(bytes))"),
                              body: L("비울지 Glint에서 확인해 주세요.", "Review Trash in Glint before emptying it."))
        }
    }
}
