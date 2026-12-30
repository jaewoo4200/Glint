import AppKit
import GlintCore
import SwiftUI
import GlintAutomation

/// One dashboard shared by the menu popover, standalone window and inert Settings preview.
/// All actions either open Glint or start a non-destructive checkup.
public struct MenuBarScreen: View {
    public static let windowID = "mac-status"
    public static var windowTitle: String { L("Glint · Mac 상태", "Glint · Mac Status") }
    static var openTitle: String { L("Mac 상태 열기", "Open Mac Status") }

    /// Leave room for both meter captions at the native font size.
    static let width: CGFloat = 406
    /// Between the wells (§10.14: 8 pt).
    static let gap: CGFloat = GlintTheme.Space.s
    /// The disk well's bar: the sidebar footer's 5 pt.
    static let barHeight: CGFloat = 5

    /// Settings › 메뉴 막대 shows this view as an inert preview: no sampling loop, no refresh, no shortcuts,
    /// no actions, and no keyboard stops (its buttons leave the Tab loop: they would do nothing). Its numbers are the
    /// window's own (MenuBarFacts(previewOf:)): the window's newest reading, or one reading taken when it has none,
    /// and the CPU load only as the window measured it; never a made-up sample.
    var preview = false
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    /// The menu bar window, so each opening (it becomes key) re-reads the disk and restarts the sampling loop.
    @State private var host = HostWindowBox()
    /// The standalone window and menu popover may both be visible.
    @AppStorage("status.showTrends") private var showTrends = true
    @AppStorage("status.showNetwork") private var showNetwork = true
    @AppStorage("status.showDevices") private var showDevices = true
    @AppStorage("status.showPower") private var showPower = true
    @State private var panelID = UUID()
    @State private var asleep = false
    @AppStorage("privacy.sharing") private var sharing = false
    /// Only the transient status item can lose its anchor. Never move an ordinary user-positioned window.
    private var menuBar: MenuBarPreference?
    @State private var presentation = 0
    /// The preview's one reading (Settings), when the window has none; nil until it lands (the wells say "—").
    @State private var previewVitals: SystemVitals?
    /// The preview's one reading of the connected devices, when the window has none.
    @State private var previewDevices: [ConnectedDevice]?

    public init(menuBar: MenuBarPreference? = nil) { self.menuBar = menuBar }

    init(preview: Bool) { self.preview = preview }

    public var body: some View {
        let facts = currentFacts
        VStack(alignment: .leading, spacing: 10) {
            header(MenuBarRules.verdict(facts), desktop: facts.vitals.map { $0.battery == nil } ?? false)
            let available = max(210, (host.window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 740)
            ViewThatFits(in: .vertical) {
                readings(facts).fixedSize(horizontal: false, vertical: true)
                ScrollView { readings(facts) }
            }
            .frame(maxHeight: preview ? nil : max(170, available - 202))
            if !preview && !sharing && model.mode == .live {
                AutomationControls(model: model.automation, windowID: GlintAutomationWindow.id)
                    .padding(.horizontal, 6)
            }
            GlintHairline()
            footer
        }
        .font(GlintTheme.Typography.body)
        .padding(14)
        .frame(width: Self.width)
        .background { StatusBackdrop() }
        .clipShape(RoundedRectangle(cornerRadius: preview ? 20 : 0, style: .continuous))
        .background { if !preview { HostWindowReader(box: host) } }
        // Fresh disk numbers every time the window opens (another app may have filled the disk meanwhile). `.task` covers
        // the first opening (with the launch work, when the menu bar window opens before the main window has); every
        // later opening makes the window key.
        .task {
            if preview {
                previewVitals = await model.menuBar.previewReading()
                previewDevices = await model.menuBar.previewDevices()
                await model.alerts.refresh()
                return
            }
            await model.ensureStarted()
            await model.refreshDisk()
            await model.alerts.refresh()
        }
        .onAppear { if !preview { panelOpened() } }
        .onChange(of: menuBar?.isInserted) { _, inserted in
            guard inserted == false else { return }
            model.menuBar.setPanel(panelID, visible: false)
            if host.window?.isVisible == true { dismiss() }
        }
        .task(id: presentation) {
            guard menuBar != nil, presentation > 0 else { return }
            // Let the system finish anchoring the popover. Some menu bar managers or changes
            // of display can leave a visible window with its entire frame outside all displays.
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard !Task.isCancelled, menuBar?.isInserted == true,
                  let window = host.window, window.isVisible else { return }
            let screens = NSScreen.screens
            let target = screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            if let target, let point = Self.recoveryOrigin(for: window.frame,
                                                            screens: screens.map(\.visibleFrame),
                                                            target: target.visibleFrame) {
                window.setFrameOrigin(point)
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            guard !preview else { return }
            asleep = true
            model.menuBar.setPanel(panelID, visible: false)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            guard !preview else { return }
            asleep = false
            if let window = host.window, window.isVisible, window.occlusionState.contains(.visible) {
                panelOpened()
                Task { await model.refreshDisk() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            guard !preview, menuBar != nil, host.window?.isVisible == true else { return }
            presentation += 1
        }
        .onDisappear { if !preview { model.menuBar.setPanel(panelID, visible: false) } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard !preview, host.owns(note) else { return }
            panelOpened()
            Task {
                await model.refreshDisk()
                await model.alerts.refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
            guard !preview, host.owns(note), let window = host.window else { return }
            let visible = !asleep && menuBar?.isInserted != false && window.isVisible && window.occlusionState.contains(.visible)
            model.menuBar.setPanel(panelID, visible: visible)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            guard !preview, host.owns(note) else { return }
            model.menuBar.setPanel(panelID, visible: false)
        }
    }

    private func panelOpened() {
        guard !asleep, menuBar?.isInserted != false else { return }
        model.menuBar.setPanel(panelID, visible: true)
        if menuBar != nil { presentation += 1 }
    }

    static func recoveryOrigin(for frame: CGRect, screens: [CGRect], target: CGRect) -> CGPoint? {
        guard !frame.isEmpty, !target.isEmpty, !screens.isEmpty,
              !screens.contains(where: {
                  let visible = $0.intersection(frame)
                  return !visible.isEmpty && visible.width >= min(frame.width, 160) && visible.height >= min(frame.height, 120)
              }) else { return nil }
        return CGPoint(x: max(target.minX, target.maxX - frame.width - 12),
                       y: max(target.minY, target.maxY - frame.height - 8))
    }

    private var currentFacts: MenuBarFacts {
        if preview {
            return MenuBarFacts(previewOf: model, taken: previewVitals, takenDevices: previewDevices, now: .now)
        }
        return MenuBarFacts(model: model, vitals: model.menuBar.vitals, cpuLoad: model.menuBar.cpuLoad, now: .now)
    }

    // MARK: Header

    private func header(_ verdict: MenuBarVerdict, desktop: Bool) -> some View {
        let name = MenuBarText.macName(mode: model.mode)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(L("Mac 상태", "Mac Health")).foregroundStyle(p.textPrimary)
                    HStack(spacing: 4) {
                        Image(systemName: verdict.symbol)
                            .font(.system(size: 15, weight: .medium))
                            .contentTransition(a.reduceMotion ? .identity : .symbolEffect(.replace))
                        Text(verdict.title)
                            .contentTransition(a.reduceMotion ? .identity : .numericText())
                    }
                    .foregroundStyle(verdict.isGood ? p.accentText : p.warningText)
                }
                .font(.system(size: 19, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                Text(name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
            StatusMac(desktop: desktop)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.standard), value: verdict)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Mac 상태, \(verdict.title)", "Mac status, \(verdict.title)"))
        .accessibilityValue(name)
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: Wells

    private func readings(_ facts: MenuBarFacts) -> some View {
        VStack(spacing: Self.gap) {
            suggestion(facts)
            wells(facts)
            if showTrends && !preview {
                let samples = model.menuBar.history
                HStack(spacing: 14) {
                    trend("CPU", samples.compactMap(\.cpu.load))
                    trend("RAM", samples.map(\.memory.usedFraction))
                    trend(L("디스크", "Disk"), samples.compactMap(\.diskFraction))
                }.padding(.horizontal, 6)
            }
        }
    }

    private func trend(_ label: String, _ points: [Double]) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.caption.bold())
            Canvas { context, size in
                guard points.count > 1 else { return }
                var path = Path()
                for (index, value) in points.enumerated() {
                    let point = CGPoint(x: size.width * Double(index) / Double(points.count - 1),
                                        y: 1 + (size.height - 2) * (1 - value))
                    if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                context.stroke(path, with: .color(p.accentText), lineWidth: 1.5)
            }.frame(height: 19)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(points.last?.formatted(.percent.precision(.fractionLength(0))) ?? "—")
    }

    private func wells(_ facts: MenuBarFacts) -> some View {
        let vitals = facts.vitals
        return VStack(spacing: Self.gap) {
            HStack(spacing: Self.gap) {
                diskWell(facts)
                let memory = MenuBarRules.memoryWell(vitals?.memory)
                MenuBarWellBody(text: memory, symbol: "memorychip", meter: .memory) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(p.hairline)
                            if let fraction = vitals?.memory.usedFraction {
                                Capsule().fill(memory.valueWarns ? p.warningText : p.accentText)
                                    .frame(width: geo.size.width * fraction)
                                    .animation(a.reduceMotion ? nil : .easeOut(duration: 0.22), value: fraction)
                            }
                        }
                    }
                    .frame(height: Self.barHeight)
                    .padding(.vertical, GlintTheme.Space.xs)
                }
                .statusSurface()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(memory.title), \(memory.accessibilityValue)")
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Self.gap) {
                if showPower {
                    MenuBarWell(text: MenuBarRules.batteryWell(vitals?.battery, read: vitals != nil), symbol: MenuBarText.powerIcon(vitals))
                }
                MenuBarWell(text: MenuBarRules.cpuWell(load: facts.cpuLoad, thermal: vitals?.cpu.thermal,
                                                       measuring: !preview || model.menuBar.isSampling), symbol: "cpu")
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Self.gap) {
                if showNetwork { networkLine(vitals?.network) }
                trashWell(facts)
            }
            .fixedSize(horizontal: false, vertical: true)
            if showPower, let health = vitals?.battery?.health {
                Text(L("배터리 상태 · ", "Battery health · ") + health).font(.caption)
            }
            if showDevices && !sharing {
                MenuBarDevicesWellView(well: MenuBarRules.devicesWell(facts.devices, reading: !preview || model.menuBar.isSampling))
            }
        }
    }

    /// 휴지통: size and item count from AlertsStore's last sizing; the whole well is the way into 정리's review of the
    /// Trash (it only opens the main window there: nothing here empties it).
    private func trashWell(_ facts: MenuBarFacts) -> some View {
        let text = MenuBarRules.trashWell(facts.trash, measuring: facts.measuringTrash, thresholdGB: facts.trashThresholdGB)
        return Button {
            perform(.reviewTrash)
        } label: {
            MenuBarWellBody(text: text, symbol: "trash", link: true)
        }
        .buttonStyle(StatusCardButtonStyle())
        .accessibilityLabel(text.title)
        .accessibilityValue(text.accessibilityValue)
        .accessibilityHint(L("Glint 창에서 정리의 휴지통을 열어요", "Open Trash in Cleanup"))
        .modifier(MenuBarPreviewInert(preview: preview))
    }

    /// 디스크: the whole well is the way into 정리 (it only opens the main window there).
    private func diskWell(_ facts: MenuBarFacts) -> some View {
        let status = model.diskStatus
        var unreadable = false
        if case .unavailable = status { unreadable = true }
        let text = MenuBarRules.diskWell(free: facts.freeBytes, purgeable: facts.purgeableBytes,
                                         thresholdGB: facts.lowSpaceThresholdGB, unreadable: unreadable)
        return Button {
            open(.cleanup)
        } label: {
            MenuBarWellBody(text: text, symbol: "internaldrive", link: true, meter: .storage) { diskBar(status) }
                .redacted(reason: status == .loading ? .placeholder : [])
        }
        .buttonStyle(StatusCardButtonStyle())
        .accessibilityLabel(text.title)
        .accessibilityValue(status == .loading ? L("디스크 정보를 불러오는 중이에요", "Reading disk usage") : text.accessibilityValue)
        .accessibilityHint(L("Glint 창에서 정리를 열어요", "Open Cleanup in Glint"))
        .modifier(MenuBarPreviewInert(preview: preview))
    }

    /// The sidebar footer's bar: the same three segments and numbers (사용 중 · 정리 가능 · 남음). Without numbers, a
    /// faint empty track (a sunken track would vanish in the well; a filled one would read as data).
    @ViewBuilder private func diskBar(_ status: AppModel.DiskStatus) -> some View {
        if case .ready(_, let usage) = status {
            let used = ShellSidebar.gb(usage.used), purgeable = ShellSidebar.gb(usage.purgeable)
            let free = ShellSidebar.gb(usage.free)
            StorageBar(segments: [
                .init(kind: .used, value: used, label: L("사용 중", "In use"), valueText: ByteCountText.gigabytes(used)),
                .init(kind: .purgeable, value: purgeable, label: L("정리 가능", "Purgeable"), valueText: ByteCountText.gigabytes(purgeable)),
                .init(kind: .free, value: free, label: L("남음", "Left"), valueText: ByteCountText.gigabytes(free)),
            ], height: Self.barHeight, hatchPurgeable: false)
            .accessibilityHidden(true)
            .padding(.vertical, GlintTheme.Space.xs)
        } else {
            // Hand-rolled empty track (no StorageBar state for "no numbers yet"; DS request filed).
            Capsule().fill(p.hairline).frame(height: Self.barHeight)
                .padding(.vertical, GlintTheme.Space.xs)
        }
    }

    /// Wi-Fi / 유선 / 셀룰러 / 연결 없음, a shape with every word (연결 없음 in warningText).
    private func networkLine(_ network: SystemVitals.Network?) -> some View {
        let line = MenuBarText.network(network)
        return VStack(alignment: .leading, spacing: 5) {
            StatusCardTitle(symbol: line.symbol, title: L("네트워크", "Network"))
            if !preview, let rates = model.menuBar.history.last?.rates {
                Text("↓ \(rates.received.formatted(.byteCount(style: .decimal)))/s  ↑ \(rates.sent.formatted(.byteCount(style: .decimal)))/s")
                    .font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.78)
            }
            Text(line.words)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(line.warns ? p.warningText : p.textSecondary)
                .lineLimit(1)
                .contentTransition(.opacity)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 60, maxHeight: .infinity, alignment: .leading)
        .statusSurface()
        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: line.words)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.warns ? L("네트워크, \(line.words), 살펴볼 것", "Network, \(line.words), needs review") : L("네트워크, \(line.words)", "Network, \(line.words)"))
        .accessibilityAddTraits(.isStaticText)
    }

    // MARK: 오늘의 제안

    /// The recommendation uses the same priority and actions as the verdict.
    private func suggestion(_ facts: MenuBarFacts) -> some View {
        let scanning = model.checkup.phase == .scanning
        let rec = MenuBarRules.recommendation(facts)
        let caution = !scanning && rec.kind != .checkup && rec.kind != .allGood
        let tint = caution ? p.warningText : p.accentText
        return VStack(alignment: .leading, spacing: 6) {
            let heading = caution ? L("확인 필요", "Needs attention") : L("오늘의 제안", "Today’s tip")
            Label(scanning ? L("점검 중", "Checking") : heading,
                  systemImage: scanning ? "stethoscope" : rec.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .accessibilityAddTraits(.isHeader)
            if scanning {
                checkupProgress
            } else {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(rec.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(p.textPrimary)
                        Text(rec.detail)
                            .font(.system(size: 12))
                            .foregroundStyle(p.textSecondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                    if rec.action != nil {
                        actionButton(rec)
                            .frame(maxWidth: 115, alignment: .trailing)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .statusSurface(tint: tint)
        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.standard), value: scanning)
    }

    /// The recommendation's one action. 점검 시작 waits for any scan or run and for a sheet on
    /// the main window, saying which (AppModel.checkupBlocker).
    private func actionButton(_ rec: MenuBarRecommendation) -> some View {
        let isCheckup = rec.action == .startCheckup
        let busy = isCheckup ? model.checkupBlocker : nil
        let sheetHolds = isCheckup && busy == nil && model.isShowingSheet
        let title = isCheckup ? Self.startTitle(busy: busy) : (rec.actionTitle ?? "")
        return Button {
            if let action = rec.action { perform(action) }
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
        }
        .buttonStyle(.borderedProminent)
        .tint(p.accentFill)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .disabled(busy != nil || sheetHolds)
        .modifier(MenuBarHelp(text: sheetHolds ? Self.sheetOpenHelp : nil))
        .accessibilityHint(sheetHolds ? Self.sheetOpenHelp : rec.sentence)
        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: title)
        .modifier(MenuBarPreviewInert(preview: preview))
    }

    static let sheetOpenHelp = L("Glint 창의 확인 창이나 기록을 닫으면 점검을 시작할 수 있어요", "Close the confirmation or History in Glint to start Checkup")

    /// "점검 시작", or what is busy right now ("점검 중…", "공간 지도 스캔 중…", "정리 작업 중…"): a checkup waits for any
    /// scan and any run.
    static func startTitle(busy: AppModel.Busy?) -> String {
        guard let busy else { return L("점검 시작", "Start Checkup") }
        if busy.isRunning { return L("\(busy.module.plainTitle) 작업 중…", "\(busy.module.plainTitle) in progress…") }
        return busy.module == .checkup ? L("점검 중…", "Checking…") : L("\(busy.module.plainTitle) 스캔 중…", "Scanning \(busy.module.plainTitle)…")
    }

    /// While a checkup scans: the same segmented ring as the main window (one arc per stage, no comet: no clock in this
    /// window), what it has found, the stage count and the time left, rolling as stages land.
    private var checkupProgress: some View {
        let store = model.checkup
        let areas = CheckupStore.Area.allCases
        // The selection so far (what the ring and the stage rows show), never the found total: the same quantity reads
        // the same number on every surface at the same moment (§12.2); only 지난 점검 says 찾음.
        let found = store.reclaimableBytes
        let left = store.waitingFor.map { CheckupCopy.waiting(for: $0) } ?? CheckupCopy.remaining(store.secondsRemaining())
        return HStack(alignment: .top, spacing: GlintTheme.Space.m) {
            ScanProgressRing(segments: areas.map { store.progress(of: $0) }, diameter: GlintTheme.Size.iconWellEmpty,
                             lineWidth: 4, sweeping: false, decorative: true)
            VStack(alignment: .leading, spacing: GlintTheme.Space.s) {
                VStack(alignment: .leading, spacing: GlintTheme.Space.xxs) {
                    Text(L("\(RecordText.bytes(found)) 확보 가능", "\(RecordText.bytes(found)) reclaimable"))
                        .font(GlintTheme.Typography.headline)
                        .foregroundStyle(p.textPrimary)
                        .contentTransition(a.reduceMotion ? .identity : .numericText())
                    Text(L("\(areas.count)단계 중 \(store.finishedStageCount)단계 끝남 · \(left)", "\(store.finishedStageCount) of \(areas.count) steps complete · \(left)"))
                        .font(GlintTheme.Typography.captionNumeral)
                        .foregroundStyle(p.textSecondary)
                        .contentTransition(a.reduceMotion ? .identity : .numericText())
                }
                .fixedSize(horizontal: false, vertical: true)
                .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.progress), value: found)
                .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.progress), value: store.finishedStageCount)
                // The eyebrow above already says 점검 중 (a heading): this element starts with what was found.
                .accessibilityElement(children: .combine)
                .accessibilityLabel(L("\(RecordText.bytes(found)) 확보 가능", "\(RecordText.bytes(found)) reclaimable"))
                .accessibilityValue(L("\(areas.count)단계 중 \(store.finishedStageCount)단계 끝남, \(left)", "\(store.finishedStageCount) of \(areas.count) steps complete, \(left)"))
                Button(L("Glint에서 보기", "View in Glint")) { open(.checkup) }
                    .buttonStyle(GlintInlineButtonStyle())
                    .accessibilityHint(L("Glint 창에서 점검 화면을 열어요", "Open Checkup in Glint"))
                    .modifier(MenuBarPreviewInert(preview: preview))
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            if !preview {
                Menu {
                    Button(L("빠른 점검", "Quick checkup")) {
                        guard !model.isShowingSheet, model.checkupBlocker == nil else { return }
                        let prior = model.clutter.focusCommonFolders
                        model.clutter.focusCommonFolders = true
                        startCheckup()
                        model.clutter.focusCommonFolders = prior
                    }.disabled(model.isShowingSheet || model.checkupBlocker != nil)
                    Divider()
                    Toggle(L("사용량 추이", "Trends"), isOn: $showTrends)
                    Toggle(L("전원", "Power"), isOn: $showPower)
                    Toggle(L("네트워크", "Network"), isOn: $showNetwork)
                    Toggle(L("연결 기기", "Devices"), isOn: $showDevices)
                } label: { Image(systemName: "slider.horizontal.3") }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel(L("표시 옵션", "Display options"))
            }
            Button(action: showSettings) {
                Image(systemName: "gearshape").frame(width: 18, height: 20)
            }
            .keyboardShortcut(preview ? nil : KeyboardShortcut(",", modifiers: .command))
            .accessibilityLabel(L("설정", "Settings"))
            .help(L("설정 (⌘,)", "Settings (⌘,)"))
            .modifier(MenuBarPreviewInert(preview: preview))
            Button(action: openMainWindow) {
                Label(L("Glint 열기", "Open Glint"), systemImage: "macwindow")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 20)
            }
            .modifier(MenuBarPreviewInert(preview: preview))
            Button { if !preview { NSApplication.shared.terminate(nil) } } label: {
                Image(systemName: "power").frame(width: 18, height: 20)
            }
            .keyboardShortcut(preview ? nil : KeyboardShortcut("q", modifiers: .command))
            .accessibilityLabel(L("Glint 종료", "Quit Glint"))
            .help(L("Glint 종료 (⌘Q)", "Quit Glint (⌘Q)"))
            .modifier(MenuBarPreviewInert(preview: preview))
        }
        .buttonStyle(.bordered)
        .foregroundStyle(p.textPrimary)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
    }

    // MARK: Actions

    /// Each action opens the main window (or Settings) and closes the status item's window (§10.14).
    private func perform(_ action: MenuBarRecommendation.Action) {
        guard !preview else { return }
        switch action {
        case .open(let module): open(module)
        case .reviewTrash:
            model.showTrashReview()
            openMainWindow()
        case .startCheckup: startCheckup()
        case .showHistory:
            if !model.isShowingSheet { model.showHistory = true }
            openMainWindow()
        }
    }

    /// The main window on `module`. A sheet up there holds the module where it is (like ⌘1–⌘6): the window only
    /// comes forward, showing the sheet.
    private func open(_ module: Module) {
        guard !preview else { return }
        if !model.isShowingSheet { model.select(module) }
        openMainWindow()
    }

    private func openMainWindow() {
        guard !preview else { return }
        openWindow(id: ShellView.mainWindowID)
        NSApplication.shared.activate()
        closeStatusWindow()
    }

    private func showSettings() {
        guard !preview else { return }
        NSApplication.shared.activate()
        openSettings()
        closeStatusWindow()
    }

    /// The status item's window goes away once an action has sent the user elsewhere. Activating the main window does
    /// not reliably take the key status from it (it stayed open in the capture runs). SwiftUI's dismiss goes through
    /// the status item, so its next click opens the window again (closing the NSWindow directly left the status item
    /// thinking it was still open: the next click did nothing).
    private func closeStatusWindow() {
        dismiss()
    }

    private func startCheckup() {
        // Checked again at the press: the window may not have redrawn since a run started.
        guard !preview, !model.isShowingSheet, model.checkupBlocker == nil else { return }
        model.select(.checkup)
        openMainWindow()
        model.checkup.scan()
    }
}

// MARK: - Wells

/// The two capacity cards share a meter baseline. Smaller readings fit on two lines.
private struct MenuBarWellBody<Accessory: View>: View {
    let text: MenuBarWellText
    let symbol: String
    var link = false
    enum Meter { case storage, memory }
    var meter: Meter?
    @ViewBuilder var accessory: Accessory
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        VStack(alignment: .leading, spacing: meter == nil ? 5 : 4) {
            if let meter {
                StatusCardTitle(symbol: symbol, title: text.title, link: link)
                let memory = meter == .memory
                let value = memory ? (text.captions.first ?? "—") : text.value
                let detail = (memory ? [text.value] + text.captions.dropFirst() : text.captions).joined(separator: " · ")
                line(value, font: .system(size: 18, weight: .semibold).monospacedDigit(),
                     warns: !memory && text.valueWarns, ink: p.textPrimary)
                accessory
                line(detail, font: .system(size: 11.5).monospacedDigit(),
                     warns: memory && text.valueWarns, ink: p.textSecondary)
            } else {
                HStack(spacing: 6) {
                    StatusCardTitle(symbol: symbol, title: text.title)
                    Spacer(minLength: 0)
                    line(text.value, font: .system(size: 13, weight: .semibold).monospacedDigit(),
                         warns: text.valueWarns, ink: p.textPrimary)
                    if link {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(p.textSecondary)
                    }
                }
                line(text.captions.joined(separator: " · "), font: .system(size: 12, weight: .medium),
                     warns: text.captionWarns, ink: p.textSecondary)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 60, maxHeight: .infinity, alignment: .leading)
        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.standard), value: text)
    }

    private func line(_ words: String, font: Font, warns: Bool, ink: Color) -> some View {
        HStack(spacing: GlintTheme.Space.xs) {
            if warns {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(GlintTheme.Typography.glyphInline)
                    .transition(.opacity)
            }
            Text(words)
                .font(font)
                .contentTransition(a.reduceMotion ? .identity : .numericText())
        }
        .foregroundStyle(warns ? p.warningText : ink)
    }
}

extension MenuBarWellBody where Accessory == EmptyView {
    init(text: MenuBarWellText, symbol: String, link: Bool = false) {
        self.init(text: text, symbol: symbol, link: link) { EmptyView() }
    }
}

/// 연결된 기기: the title, then one line per device (its shape, name and battery; under 20 % the battery draws
/// exclamationmark.circle.fill in warningText), or the one line saying why there are none, and "외 N개". Information
/// only (nothing here touches a device): one VoiceOver element read as text.
private struct MenuBarDevicesWellView: View {
    let well: MenuBarDevicesWell
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        lines
            .statusSurface()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(well.title), \(well.accessibilityValue)")
            .accessibilityAddTraits(.isStaticText)
    }

    private var lines: some View {
        VStack(alignment: .leading, spacing: 4) {
            StatusCardTitle(symbol: "headphones", title: well.title)
                .padding(.bottom, 2)
            if let placeholder = well.placeholder {
                Text(placeholder)
                    .font(GlintTheme.Typography.captionNumeral)
                    .foregroundStyle(p.textSecondary)
            }
            ForEach(well.rows) { row in
                HStack(spacing: GlintTheme.Space.xs) {
                    Image(systemName: row.symbol)
                        .font(GlintTheme.Typography.glyphInline)
                        .foregroundStyle(p.textSecondary)
                        .frame(width: 18)
                    Text(row.name)
                        .font(GlintTheme.Typography.callout)
                        .foregroundStyle(p.textPrimary)
                        .truncationMode(.tail)
                    Spacer(minLength: GlintTheme.Space.s)
                    HStack(spacing: GlintTheme.Space.xs) {
                        if row.warns {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(GlintTheme.Typography.glyphInline)
                        }
                        Text(row.battery)
                            .font(GlintTheme.Typography.captionNumeral)
                            .contentTransition(a.reduceMotion ? .identity : .numericText())
                    }
                    .foregroundStyle(row.warns ? p.warningText : p.textSecondary)
                }
            }
            if let more = well.moreText {
                Text(more)
                    .font(GlintTheme.Typography.captionNumeral)
                    .foregroundStyle(p.textSecondary)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.standard), value: well)
    }
}

private struct MenuBarWell: View {
    let text: MenuBarWellText
    let symbol: String

    var body: some View {
        MenuBarWellBody(text: text, symbol: symbol)
            .statusSurface()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(text.title), \(text.accessibilityValue)")
            .accessibilityAddTraits(.isStaticText)
    }
}

/// `.help` only when there is something to say: an empty string still installs a tooltip.
private struct MenuBarHelp: ViewModifier {
    let text: String?

    func body(content: Content) -> some View {
        if let text {
            content.help(text)
        } else {
            content
        }
    }
}

/// Settings › 메뉴 막대 preview: the buttons stay drawn exactly as in the real window but leave the Tab loop (they do
/// nothing there, and VoiceOver skips the whole preview). The real window keeps the buttons' own focus behaviour.
private struct MenuBarPreviewInert: ViewModifier {
    let preview: Bool

    func body(content: Content) -> some View {
        if preview {
            content.focusable(false)
        } else {
            content
        }
    }
}
