import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import Testing

/// The menu bar window's "Mac 상태" (DESIGN.md §10.14): the verdict's thresholds, the recommendation's priority, the
/// wells' words, and the sampling loop's lifecycle (MenuBarStore), all without a window.
@Suite struct MenuBarTests {
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Seoul")!
        return c
    }()

    /// 2026-10-28 14:00 KST.
    static let now = Date(timeIntervalSince1970: 1_793_163_600)
    static let day: TimeInterval = 86_400
    /// The sample Mac: 64 GB at 47 % under normal pressure, CPU 26 % cool, a full battery on the charger, Wi-Fi.
    static let vitals = SystemVitals.sample(now: now)

    /// A healthy Mac: 118 GB free of 494 GB, nothing in 성능, checked yesterday.
    static func facts(vitals: SystemVitals? = MenuBarTests.vitals, cpuLoad: Double? = 0.26,
                      free: ByteCount? = 118_000_000_000, purgeable: ByteCount? = 12_900_000_000,
                      total: ByteCount? = 494_000_000_000, broken: Int = 0, snapshots: Int = 0,
                      lastCheckup: Date? = MenuBarTests.now.addingTimeInterval(-MenuBarTests.day),
                      trash: TrashReading? = MenuBarTests.trash(1_800_000_000),
                      devices: [ConnectedDevice]? = ConnectedDevice.samples) -> MenuBarFacts {
        MenuBarFacts(vitals: vitals, cpuLoad: cpuLoad, freeBytes: free, purgeableBytes: purgeable, totalBytes: total,
                     brokenLoginItems: broken, localSnapshots: snapshots, lastCheckup: lastCheckup, now: MenuBarTests.now,
                     trash: trash, devices: devices)
    }

    static func trash(_ bytes: ByteCount, items: Int = 4, truncated: Bool = false) -> TrashReading {
        TrashReading(outcome: .measured(bytes: bytes, itemCount: items, truncated: truncated), measuredAt: now)
    }

    static func device(_ name: String, _ kind: ConnectedDevice.Kind, _ battery: Int?, connected: Bool = true) -> ConnectedDevice {
        ConnectedDevice(id: name, name: name, kind: kind, batteryPercent: battery, isConnected: connected)
    }

    static func with(_ change: (inout SystemVitals) -> Void) -> SystemVitals {
        var v = vitals
        change(&v)
        return v
    }

    // MARK: Verdict

    @Test("a healthy Mac: 좋아요 with the check, nothing to look at")
    func healthy() {
        let f = Self.facts()
        #expect(MenuBarRules.concerns(f).isEmpty)
        #expect(MenuBarRules.verdict(f) == .good)
        #expect(MenuBarRules.verdict(f).title == "좋아요")
        #expect(MenuBarRules.verdict(f).symbol == "checkmark.circle.fill")
    }

    @Test("free space: under 설정 › 알림's threshold is a concern, the threshold itself is not")
    func diskThreshold() {
        #expect(MenuBarRules.concerns(Self.facts(free: 19_999_999_999)) == [.lowDisk])
        #expect(MenuBarRules.concerns(Self.facts(free: 20_000_000_000)).isEmpty)
        var f = Self.facts(free: 40_000_000_000)
        f.lowSpaceThresholdGB = 50
        #expect(MenuBarRules.concerns(f) == [.lowDisk])
        // Not read yet, or unreadable: nothing is guessed.
        #expect(MenuBarRules.concerns(Self.facts(free: nil, total: nil)).isEmpty)
        #expect(!MenuBarRules.isLowDisk(free: nil, thresholdGB: 20))
    }

    @Test("Trash: over 설정 › 알림's threshold is a concern; unread or unreadable is not")
    func trashThreshold() {
        #expect(MenuBarRules.concerns(Self.facts(trash: Self.trash(5_000_000_001))) == [.trashFull])
        #expect(MenuBarRules.concerns(Self.facts(trash: Self.trash(5_000_000_000))).isEmpty)
        var f = Self.facts(trash: Self.trash(1_800_000_000))
        f.trashThresholdGB = 1
        #expect(MenuBarRules.concerns(f) == [.trashFull])
        #expect(MenuBarRules.concerns(Self.facts(trash: nil)).isEmpty)
        let gated = TrashReading(outcome: .needsFullDiskAccess, measuredAt: Self.now)
        #expect(MenuBarRules.concerns(Self.facts(trash: gated)).isEmpty)
    }

    @Test("memory pressure warning and critical are concerns, normal is not")
    func memoryThreshold() {
        for (pressure, concern) in [(SystemVitals.MemoryPressure.normal, false), (.warning, true), (.critical, true)] {
            let v = Self.with { $0.memory.pressure = pressure }
            #expect(MenuBarRules.concerns(Self.facts(vitals: v)).contains(.memoryPressure) == concern)
        }
    }

    @Test("thermal serious and critical are concerns, fair is not")
    func thermalThreshold() {
        for (thermal, concern) in [(SystemVitals.Thermal.nominal, false), (.fair, false), (.serious, true), (.critical, true)] {
            let v = Self.with { $0.cpu.thermal = thermal }
            #expect(MenuBarRules.concerns(Self.facts(vitals: v)).contains(.thermal) == concern)
        }
    }

    @Test("battery: under 20 % on the battery is a concern; 20 %, charging or a desktop is not")
    func batteryThreshold() {
        func concern(_ battery: SystemVitals.Battery?) -> Bool {
            MenuBarRules.concerns(Self.facts(vitals: Self.with { $0.battery = battery })).contains(.lowBattery)
        }
        let cases: [(SystemVitals.Battery?, Bool)] = [
            (.init(percent: 19, state: .discharging), true),
            (.init(percent: 20, state: .discharging), false),
            (.init(percent: 5, state: .charging), false),
            (.init(percent: 5, state: .acPower), false),
            (nil, false),
        ]
        for (battery, expected) in cases {
            let actual = concern(battery)
            #expect(actual == expected)
        }
    }

    @Test("no network is a concern; any connection is not")
    func networkThreshold() {
        #expect(MenuBarRules.concerns(Self.facts(vitals: Self.with { $0.network = .disconnected })) == [.offline])
        for interface in [SystemVitals.NetworkInterface.wifi, .wired, .cellular, .other] {
            #expect(MenuBarRules.concerns(Self.facts(vitals: Self.with { $0.network = .connected(interface) })).isEmpty)
        }
    }

    @Test("성능: any row worth a look is one concern, however many rows")
    func performanceConcern() {
        #expect(MenuBarRules.concerns(Self.facts(broken: 2, snapshots: 1)) == [.performance])
    }

    @Test("each concern counts once: 살펴볼 것 N개 with the exclamation shape")
    func verdictCounts() {
        let v = Self.with {
            $0.memory.pressure = .critical
            $0.cpu.thermal = .serious
            $0.battery = .init(percent: 12, state: .discharging)
            $0.network = .disconnected
        }
        let f = Self.facts(vitals: v, free: 1_000_000_000, broken: 3, snapshots: 2, trash: Self.trash(9_000_000_000),
                           devices: [Self.device("Magic Mouse", .mouse, 9), Self.device("Magic Keyboard", .keyboard, 5)])
        #expect(MenuBarRules.concerns(f) == MenuBarConcern.allCases)
        #expect(MenuBarRules.verdict(f) == .attention(8))
        #expect(MenuBarRules.verdict(f).title == "살펴볼 것 8개")
        #expect(MenuBarRules.verdict(f).symbol == "exclamationmark.circle.fill")
        #expect(MenuBarRules.verdict(Self.facts(vitals: Self.with { $0.network = .disconnected })).title == "살펴볼 것 1개")
    }

    @Test("before the first reading only the disk and 성능 can speak")
    func noVitalsYet() {
        #expect(MenuBarRules.verdict(Self.facts(vitals: nil)) == .good)
        #expect(MenuBarRules.verdict(Self.facts(vitals: nil, free: 1_000_000_000)) == .attention(1))
    }

    // MARK: Recommendation

    @Test("① 성능's rows come first, with their two kinds counted")
    func priorityPerformance() {
        let v = Self.with { $0.memory.pressure = .warning }
        let rec = MenuBarRules.recommendation(Self.facts(vitals: v, free: 1_000_000_000, broken: 2, snapshots: 1,
                                                         lastCheckup: nil), calendar: Self.calendar)
        #expect(rec.kind == .performance)
        #expect(rec.title == "성능에서 살펴볼 항목이 3개 있어요")
        #expect(rec.detail == "깨진 항목 2개 · 로컬 스냅샷 1개")
        #expect(rec.action == .open(.performance))
        #expect(rec.actionTitle == "성능 보기")
        #expect(rec.symbol == Module.performance.symbol)
    }

    @Test("② then free space under 10 %, in the footer's own number")
    func priorityDisk() {
        let v = Self.with { $0.memory.pressure = .warning }
        let rec = MenuBarRules.recommendation(Self.facts(vitals: v, free: 8_240_000_000, lastCheckup: nil),
                                              calendar: Self.calendar)
        #expect(rec.kind == .lowDisk)
        #expect(rec.title == "남은 공간이 8.2 GB뿐이에요")
        #expect(rec.action == .open(.clutter))
    }

    @Test("avoid prompting a routine scan when the current Mac needs attention")
    func priorityBeforeRoutineCheckup() {
        let hot = Self.with { $0.cpu.thermal = .serious }
        let low = Self.with { $0.battery = .init(percent: 12, state: .discharging) }
        let critical = Self.with { $0.memory.pressure = .critical }
        #expect(MenuBarRules.recommendation(Self.facts(vitals: hot, lastCheckup: nil)).kind == .thermal)
        #expect(MenuBarRules.recommendation(Self.facts(vitals: low, lastCheckup: nil)).kind == .lowBattery)
        #expect(MenuBarRules.recommendation(Self.facts(vitals: critical, lastCheckup: nil)).kind == .memory)
    }

    @Test("all themes have a complete mesh, stable preference IDs and a safe fallback")
    func designChoices() {
        #expect(GlintLook.selected("unknown") == .glass)
        for look in GlintLook.allCases {
            #expect(GlintLook.selected(look.rawValue) == look)
            for dark in [true, false] {
                #expect(look.mesh(dark: dark).count == 16)
                #expect(look.palette(dark: dark, contrast: false).mesh.count == 16)
                let high = look.palette(dark: dark, contrast: true)
                #expect(high.accentText == GlintTheme.fixed(dark: dark, increaseContrast: true).accentText)
                #expect(high.warningText == GlintTheme.fixed(dark: dark, increaseContrast: true).warningText)
            }
        }
    }

    @Test("power glyphs distinguish missing readings, desktop, charge and remaining battery")
    func powerIcons() {
        #expect(MenuBarText.powerIcon(nil) == "bolt")
        #expect(MenuBarText.powerIcon(Self.with { $0.battery = nil }) == "powerplug")
        #expect(MenuBarText.powerIcon(Self.vitals) == "battery.100percent")
        #expect(MenuBarText.powerIcon(Self.with { $0.battery = .init(percent: 18, state: .discharging) }) == "battery.25percent")
        #expect(MenuBarText.powerIcon(Self.with { $0.battery = .init(percent: 18, state: .charging) }) == "battery.100percent.bolt")
    }

    @Test("③ then a checkup 7 days old or more, or none; 6 days is still recent")
    func priorityCheckup() {
        let v = Self.with { $0.memory.pressure = .warning }
        let never = MenuBarRules.recommendation(Self.facts(vitals: v, lastCheckup: nil), calendar: Self.calendar)
        #expect(never.kind == .checkup)
        #expect(never.title == "아직 점검한 적이 없어요")
        #expect(never.action == .startCheckup)
        #expect(never.actionTitle == "점검 시작")
        #expect(never.detail == "확인하기 전에는 아무것도 지우지 않아요")

        let week = MenuBarRules.recommendation(Self.facts(vitals: v, lastCheckup: Self.now.addingTimeInterval(-7 * Self.day)),
                                               calendar: Self.calendar)
        #expect(week.kind == .checkup)
        #expect(week.title == "마지막 점검이 7일 전이에요")
        let old = MenuBarRules.recommendation(Self.facts(lastCheckup: Self.now.addingTimeInterval(-45 * Self.day)),
                                              calendar: Self.calendar)
        #expect(old.title == "마지막 점검이 45일 전이에요")

        let six = MenuBarRules.recommendation(Self.facts(vitals: v, lastCheckup: Self.now.addingTimeInterval(-6 * Self.day)),
                                              calendar: Self.calendar)
        #expect(six.kind == .memory)
    }

    @Test("④ then memory pressure")
    func priorityMemory() {
        let rec = MenuBarRules.recommendation(Self.facts(vitals: Self.with { $0.memory.pressure = .critical }),
                                              calendar: Self.calendar)
        #expect(rec.kind == .memory)
        #expect(rec.title == "메모리가 빠듯해요")
        #expect(rec.detail == "무거운 앱을 닫아 보세요")
        #expect(rec.action == .open(.performance))
    }

    @Test("⑤ 다 좋아요 with the last checkup, only when nothing is worth a look")
    func priorityAllGood() {
        let yesterday = MenuBarRules.recommendation(Self.facts(), calendar: Self.calendar)
        #expect(yesterday.kind == .allGood)
        #expect(yesterday.title == "다 좋아요")
        #expect(yesterday.detail == "마지막 점검 어제")
        #expect(yesterday.action == .showHistory)
        #expect(yesterday.actionTitle == "기록 보기")
        #expect(MenuBarRules.recommendation(Self.facts(lastCheckup: Self.now), calendar: Self.calendar).detail == "마지막 점검 오늘")
        #expect(MenuBarRules.recommendation(Self.facts(lastCheckup: Self.now.addingTimeInterval(-3 * Self.day)),
                                            calendar: Self.calendar).detail == "마지막 점검 3일 전")
    }

    @Test("a concern none of ①–④ covers is said plainly with no action, never 다 좋아요 under a counted verdict")
    func uncoveredConcerns() {
        let hot = MenuBarRules.recommendation(Self.facts(vitals: Self.with { $0.cpu.thermal = .critical }), calendar: Self.calendar)
        #expect(hot.kind == .thermal && hot.action == nil && hot.title == "Mac이 뜨거워요")
        let low = MenuBarRules.recommendation(
            Self.facts(vitals: Self.with { $0.battery = .init(percent: 12, state: .discharging) }), calendar: Self.calendar)
        #expect(low.kind == .lowBattery && low.action == nil && low.title == "배터리가 12 % 남았어요")
        let offline = MenuBarRules.recommendation(Self.facts(vitals: Self.with { $0.network = .disconnected }),
                                                  calendar: Self.calendar)
        #expect(offline.kind == .offline && offline.action == nil)
        // Whatever the vitals, 다 좋아요 appears only with a 좋아요 verdict.
        for thermal in [SystemVitals.Thermal.nominal, .fair, .serious, .critical] {
            for network in [SystemVitals.Network.connected(.wifi), .disconnected] {
                let f = Self.facts(vitals: Self.with { $0.cpu.thermal = thermal; $0.network = network })
                let good = MenuBarRules.recommendation(f, calendar: Self.calendar).kind == .allGood
                #expect(good == (MenuBarRules.verdict(f) == .good))
            }
        }
    }

    @Test("the recommendation's hint is its sentence")
    func sentence() {
        let rec = MenuBarRules.recommendation(Self.facts(), calendar: Self.calendar)
        #expect(rec.sentence == "다 좋아요. 마지막 점검 어제")
    }

    @Test("calendar days, not 24-hour periods: last night is 어제")
    func days() {
        let lastNight = Self.now.addingTimeInterval(-15 * 3_600)    // 23:00 the day before, KST
        #expect(MenuBarRules.daysSince(lastNight, now: Self.now, calendar: Self.calendar) == 1)
        #expect(MenuBarRules.daysSince(Self.now.addingTimeInterval(60), now: Self.now, calendar: Self.calendar) == 0)
        #expect(MenuBarRules.relativeDays(0) == "오늘")
        #expect(MenuBarRules.relativeDays(1) == "어제")
        #expect(MenuBarRules.relativeDays(12) == "12일 전")
    }

    // MARK: Wells

    @Test("디스크: 여유 and 정리 가능 in ByteCountText's numbers, the exclamation under 10 %")
    func diskWell() {
        let well = MenuBarRules.diskWell(free: 118_000_000_000, purgeable: 12_900_000_000, thresholdGB: 20)
        #expect(well.value == "여유 118 GB")
        #expect(well.captions == ["정리 가능 12.9 GB"])
        #expect(!well.warns)
        #expect(well.accessibilityValue == "여유 118 GB, 정리 가능 12.9 GB")
        // The same number as the sidebar footer (GlintDiskFooter writes ByteCountText.gigabytes of the same bytes).
        #expect(MenuBarText.bytes(212_400_000_000) == ByteCountText.gigabytes(ShellSidebar.gb(212_400_000_000)))
        let low = MenuBarRules.diskWell(free: 8_240_000_000, purgeable: 0, thresholdGB: 20)
        #expect(low.valueWarns && low.accessibilityValue.hasSuffix("살펴볼 것"))
        #expect(MenuBarRules.diskWell(free: nil, purgeable: nil, thresholdGB: 20).value == "여유 —")
        #expect(MenuBarRules.diskWell(free: nil, purgeable: nil, thresholdGB: 20, unreadable: true).captions == ["읽지 못했어요"])
    }

    @Test("메모리: pressure in words, the share in use and the binary gigabytes the Mac shows")
    func memoryWell() {
        let well = MenuBarRules.memoryWell(Self.vitals.memory)
        #expect(well.title == "메모리")
        #expect(well.value == "압력 보통")
        #expect(well.captions == ["47 % 사용", "64 GB 중 30 GB"])
        #expect(!well.warns)
        let tight = MenuBarRules.memoryWell(SystemVitals.Memory(totalBytes: 8_589_934_592, usedBytes: 5_583_457_485,
                                                               pressure: .warning))
        #expect(tight.value == "압력 높음" && tight.valueWarns)
        #expect(tight.captions == ["65 % 사용", "8 GB 중 5.2 GB"])
        #expect(MenuBarRules.memoryWell(SystemVitals.Memory(totalBytes: 1, usedBytes: 1, pressure: .critical)).value == "압력 심각")
    }

    @Test("배터리: percent and state; a desktop runs on power; low on the battery warns")
    func batteryWell() {
        let full = MenuBarRules.batteryWell(Self.vitals.battery, read: true)
        #expect(full.value == "100 %" && full.captions == ["충전 완료"] && !full.warns)
        #expect(MenuBarRules.batteryWell(.init(percent: 63, state: .charging), read: true).captions == ["충전 중"])
        #expect(MenuBarRules.batteryWell(.init(percent: 80, state: .acPower), read: true).captions == ["전원 연결"])
        let low = MenuBarRules.batteryWell(.init(percent: 12, state: .discharging), read: true)
        #expect(low.value == "12 %" && low.captions == ["배터리 사용 중"] && low.valueWarns)
        let desktop = MenuBarRules.batteryWell(nil, read: true)
        #expect(desktop.value == "전원 연결" && desktop.captions == ["데스크톱"])
        #expect(MenuBarRules.batteryWell(nil, read: false).value == "—")
    }

    @Test("CPU: 재는 중 until the second reading, then 부하; heat warns on its own line")
    func cpuWell() {
        #expect(MenuBarRules.cpuWell(load: nil, thermal: .nominal).value == "재는 중")
        // Where nothing is being measured (Settings' preview while the window is closed): a dash, not 재는 중.
        #expect(MenuBarRules.cpuWell(load: nil, thermal: .nominal, measuring: false).value == "부하 —")
        #expect(MenuBarRules.cpuWell(load: 0.26, thermal: .nominal, measuring: false).value == "부하 26 %")
        let cool = MenuBarRules.cpuWell(load: 0.26, thermal: .nominal)
        #expect(cool.value == "부하 26 %" && cool.captions == ["열 상태 정상"] && !cool.warns)
        #expect(MenuBarRules.cpuWell(load: 0.5, thermal: .fair).captions == ["열 상태 약간 따뜻함"])
        let hot = MenuBarRules.cpuWell(load: 0.9, thermal: .serious)
        #expect(hot.captions == ["열 상태 뜨거움"] && hot.captionWarns && !hot.valueWarns)
        #expect(MenuBarRules.cpuWell(load: 1, thermal: .critical).captions == ["열 상태 매우 뜨거움"])
    }

    @Test("network: a shape for every state, 연결 없음 warns")
    func networkLine() {
        #expect(MenuBarText.network(.connected(.wifi)) == ("wifi", "Wi-Fi 연결됨", false))
        #expect(MenuBarText.network(.connected(.wired)) == ("cable.connector", "유선 연결됨", false))
        #expect(MenuBarText.network(.connected(.cellular)) == ("antenna.radiowaves.left.and.right", "셀룰러", false))
        #expect(MenuBarText.network(.disconnected) == ("wifi.slash", "연결 없음", true))
    }

    @Test("numbers: a space before %, binary gigabytes for memory")
    func numbers() {
        #expect(MenuBarText.percent(fraction: 0.004) == "0 %")
        #expect(MenuBarText.percent(fraction: 1.2) == "100 %")
        #expect(MenuBarText.memory(68_719_476_736) == "64 GB")
        #expect(MenuBarText.memory(17_179_869_184) == "16 GB")
        #expect(MenuBarText.memory(1_610_612_736) == "1.5 GB")
        #expect(MenuBarText.macName(mode: .fake) == "MacBook Pro")
    }

    @Test("③ a Trash over its threshold: 휴지통 비우기 확인 opens 정리's Trash review, after free space")
    func priorityTrash() {
        let rec = MenuBarRules.recommendation(Self.facts(lastCheckup: nil, trash: Self.trash(7_300_000_000)),
                                              calendar: Self.calendar)
        #expect(rec.kind == .trash)
        #expect(rec.title == "휴지통이 7.3 GB예요")
        #expect(rec.action == .reviewTrash)
        #expect(rec.actionTitle == "휴지통 비우기 확인")
        let disk = MenuBarRules.recommendation(Self.facts(free: 8_240_000_000, trash: Self.trash(7_300_000_000)),
                                               calendar: Self.calendar)
        #expect(disk.kind == .lowDisk)
    }

    @Test("휴지통 well: size and items, — while the first sizing runs, the reason when it cannot be read")
    func trashWell() {
        let well = MenuBarRules.trashWell(Self.trash(1_756_200_000), measuring: false, thresholdGB: 5)
        #expect(well.title == "휴지통" && well.value == "1.8 GB" && well.captions == ["항목 4개"] && !well.warns)
        #expect(MenuBarRules.trashWell(Self.trash(1_000, items: 3_408, truncated: true), measuring: false, thresholdGB: 5)
            .captions == ["항목 3,408개 이상"])
        let over = MenuBarRules.trashWell(Self.trash(6_000_000_000), measuring: false, thresholdGB: 5)
        #expect(over.valueWarns && over.accessibilityValue.hasSuffix("살펴볼 것"))
        #expect(MenuBarRules.trashWell(nil, measuring: true, thresholdGB: 5).captions == ["읽는 중"])
        #expect(MenuBarRules.trashWell(nil, measuring: true, thresholdGB: 5).value == "—")
        let gated = MenuBarRules.trashWell(TrashReading(outcome: .needsFullDiskAccess, measuredAt: Self.now),
                                           measuring: false, thresholdGB: 5)
        #expect(gated.value == "—" && gated.captions == ["전체 디스크 접근 필요"] && !gated.warns)
        let unreadable = MenuBarRules.trashWell(TrashReading(outcome: .unreadable(posixCode: EIO), measuredAt: Self.now),
                                                measuring: false, thresholdGB: 5)
        #expect(unreadable.captions == ["읽지 못했어요"])
    }

    // MARK: Facts from the stores

    @Test("the window reads the sidebar footer's disk, 성능's badge and the newest 점검")
    func factsFromModel() async {
        let model = AppModel(services: .fake(), mode: .fake, defaults: TestDefaults.suite("menubar"))
        await model.ensureStarted()
        for _ in 0..<200 where model.checkup.lastScans.isEmpty { await Task.yield() }
        let facts = MenuBarFacts(model: model, vitals: Self.vitals, cpuLoad: nil, now: Date())
        guard case .ready(_, let usage) = model.diskStatus else {
            Issue.record("the fake disk should be read")
            return
        }
        #expect(facts.freeBytes == usage.free)
        #expect(facts.purgeableBytes == usage.purgeable)
        #expect(facts.totalBytes == usage.used + usage.purgeable + usage.free)
        #expect(facts.performanceAttention == model.performance.attentionCount)
        let newest = model.checkup.lastScans.filter { $0.module == .checkup }.map(\.finishedAt).max()
        #expect(newest != nil && facts.lastCheckup == newest)
        #expect(facts.lowSpaceThresholdGB == model.settings.lowSpaceThresholdGB)
        #expect(facts.trashThresholdGB == model.settings.trashSizeThresholdGB)
        await model.alerts.refresh()
        let measured = MenuBarFacts(model: model, vitals: Self.vitals, cpuLoad: nil, now: Date())
        #expect(measured.trash != nil && measured.trash == model.alerts.trashReading)
    }

    @Test("성능's count splits into removable broken agents and local snapshots")
    func factsSplitPerformance() async throws {
        var sample = SampleData.standard
        let plist = sample.home + "/Library/LaunchAgents/com.example.gone.agent.plist"
        sample.items.append(SampleItem(path: plist, kind: .file, bytes: 4_096, modified: sample.reference,
                                       ownerUID: sample.uid))
        sample.launchdPlists.append(LaunchdJob(plistURL: URL(filePath: plist), label: "com.example.gone.agent",
                                               domain: .gui(uid: sample.uid), program: "/Applications/Gone.app/Contents/MacOS/gone",
                                               associatedBundleIDs: [], programExists: false, isPlaceholder: false))
        let model = AppModel(services: .fake(timing: .instant, world: FakeWorld(sample: sample)), mode: .fake,
                             defaults: TestDefaults.suite("menubar"))
        let idle = MenuBarFacts(model: model, vitals: Self.vitals, cpuLoad: nil, now: Self.now)
        #expect(idle.brokenLoginItems == 0 && idle.localSnapshots == 0)     // 성능 not scanned: nothing counted
        model.performance.startScan()
        await model.performance.awaitTask()
        let performance = model.performance
        try #require(performance.remainingBrokenItems.map(\.label) == ["com.example.gone.agent"])
        let facts = MenuBarFacts(model: model, vitals: Self.vitals, cpuLoad: nil, now: Self.now)
        #expect(facts.brokenLoginItems == 1)
        #expect(facts.localSnapshots == performance.remainingSnapshots.count && facts.localSnapshots == 2)
        #expect(facts.performanceAttention == performance.attentionCount)
        let rec = MenuBarRules.recommendation(facts, calendar: Self.calendar)
        #expect(rec.title == "성능에서 살펴볼 항목이 3개 있어요")
        #expect(rec.detail == "깨진 항목 1개 · 로컬 스냅샷 2개")
    }

    @Test("Settings' preview shows the window's numbers, never its own")
    func previewFacts() async {
        // Live, the window never opened: the preview's one reading, but no CPU load (a lone live reading's load is
        // a delta over an unknown stretch), and nothing at all before that reading lands.
        let live = AppModel(services: .fake(), mode: .live, defaults: TestDefaults.suite("menubar"))
        let before = MenuBarFacts(previewOf: live, taken: nil, now: Self.now)
        #expect(before.vitals == nil && before.cpuLoad == nil)
        #expect(MenuBarRules.memoryWell(before.vitals?.memory).value == "압력 —")
        #expect(MenuBarRules.batteryWell(before.vitals?.battery, read: before.vitals != nil).value == "—")
        let desktop = Self.with { $0.battery = nil; $0.memory.pressure = .warning }
        let taken = MenuBarFacts(previewOf: live, taken: desktop, now: Self.now)
        #expect(taken.vitals == desktop && taken.cpuLoad == nil)
        #expect(MenuBarRules.concerns(taken).contains(.memoryPressure))     // a real concern reaches the verdict
        #expect(MenuBarRules.batteryWell(taken.vitals?.battery, read: true).captions == ["데스크톱"])

        // Once the window has read the Mac, the preview shows that reading and load, whatever it took itself.
        await openWindow(live.menuBar, readings: 2)
        let window = MenuBarFacts(previewOf: live, taken: desktop, now: Self.now)
        #expect(window.vitals == live.menuBar.vitals && window.cpuLoad == live.menuBar.cpuLoad && window.cpuLoad != nil)

        // Fake data: the fake world's reading, whose load is the one the window shows too.
        let fake = AppModel(services: .fake(), mode: .fake, defaults: TestDefaults.suite("menubar"))
        let reading = await fake.menuBar.previewReading()
        let preview = MenuBarFacts(previewOf: fake, taken: reading, now: Self.now)
        #expect(preview.vitals == reading && preview.cpuLoad == reading.cpu.load)
    }

    /// The window opens until its store has taken `readings` readings, then goes away. AppModel's store keeps the
    /// real pauses, so two readings take the first second.
    private func openWindow(_ store: MenuBarStore, readings: Int) async {
        let task = Task { await store.run() }
        for _ in 0..<400 where store.freshSamples < readings { try? await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        await task.value
    }

    @Test("one menu bar store per app")
    func oneStore() {
        let model = AppModel(services: .fake(), mode: .fake, defaults: TestDefaults.suite("menubar"))
        #expect(model.menuBar === model.menuBar)
        #expect(model.menuBar.vitals == nil && !model.menuBar.isSampling)
    }
}

// MARK: - Sampling loop

/// A provider that counts its readings (the fake world's sample Mac, CPU 26 % from the first one).
private actor CountingVitals: SystemVitalsProviding {
    private(set) var calls = 0

    func sample() async -> SystemVitals {
        calls += 1
        return SystemVitals.sample(now: Date(timeIntervalSince1970: Double(calls)))
    }
}

/// A device provider that counts its readings (the fake world's three sample devices).
private actor CountingDevices: ConnectedDevicesProviding {
    private(set) var calls = 0

    func devices() async -> [ConnectedDevice] {
        calls += 1
        return ConnectedDevice.samples
    }
}

/// Scripted pauses: records each one, lets `remaining` of them pass, then ends the loop like a cancellation.
@MainActor private final class ScriptedSleep {
    private(set) var pauses: [Duration] = []
    var remaining: Int

    init(remaining: Int) { self.remaining = remaining }

    func sleep(_ pause: Duration) async throws {
        pauses.append(pause)
        guard remaining > 0 else { throw CancellationError() }
        remaining -= 1
        await Task.yield()
    }
}

extension MenuBarTests {
    @Test("recover a detached popover below the display, respecting the target menu and Dock")
    func offscreenStatus() {
        let primary = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let other = CGRect(x: -1080, y: -306, width: 1080, height: 1920)
        let usable = CGRect(x: -1080, y: -292, width: 1080, height: 1860)
        let lost = CGRect(x: 0, y: -680, width: 320, height: 656)
        let origin = MenuBarScreen.recoveryOrigin(for: lost, screens: [primary, other], target: usable)
        #expect(origin == CGPoint(x: -332, y: 904))
        for frame in [lost.offsetBy(dx: -650, dy: 720), lost.offsetBy(dx: 10, dy: 900), .zero] {
            #expect(MenuBarScreen.recoveryOrigin(for: frame, screens: [primary, other], target: usable) == nil)
        }
    }

    @Test func recoverWhenOnlyAnEdgeRemains() {
        let usable = CGRect(x: 0, y: 0, width: 1440, height: 850)
        let frame = CGRect(x: 1430, y: 10, width: 406, height: 640)
        let point = MenuBarScreen.recoveryOrigin(for: frame, screens: [usable], target: usable)
        #expect(point == CGPoint(x: 1022, y: 202))
    }

    @Suite("Menu bar sampling") struct Sampling {
        @Test func eightHoursOfSyntheticSamplesStayBounded() async {
            let sleeper = ScriptedSleep(remaining: 14_400)
            let store = MenuBarStore(vitals: CountingVitals(), devices: CountingDevices(), sleep: { [sleeper] in try await sleeper.sleep($0) })
            await store.run()
            #expect(store.freshSamples == 14_401)
            #expect(store.history.count == 30)
            #expect(!store.isSampling)
        }

        @Test("status window and menu popover share readings until the last visible panel closes")
        func twoPanels() async throws {
            let vitals = CountingVitals()
            let store = MenuBarStore(vitals: vitals, devices: CountingDevices())
            let window = UUID(), popover = UUID()
            store.setPanel(window, visible: true)
            defer { store.setPanel(window, visible: false); store.setPanel(popover, visible: false) }
            for _ in 0..<400 where store.freshSamples == 0 { try await Task.sleep(for: .milliseconds(2)) }
            store.setPanel(window, visible: true)
            store.setPanel(popover, visible: true)
            try await Task.sleep(for: .milliseconds(20))
            store.setPanel(popover, visible: false)
            store.setPanel(popover, visible: false)
            try await Task.sleep(for: .milliseconds(20))
            #expect(store.isSampling)
            #expect(await vitals.calls == 1)
            store.setPanel(window, visible: false)
            for _ in 0..<400 where store.isSampling { try await Task.sleep(for: .milliseconds(2)) }
            #expect(!store.isSampling)
        }

        @Test("a panel hidden immediately does not start a sampler")
        func instantClose() async {
            let vitals = CountingVitals()
            let store = MenuBarStore(vitals: vitals, devices: CountingDevices())
            let panel = UUID()
            store.setPanel(panel, visible: true)
            store.setPanel(panel, visible: false)
            await Task.yield()
            #expect(!store.isSampling)
            #expect(await vitals.calls == 0)
        }

        @Test("two readings a second apart, then one every 2 s")
        func cadence() async {
            let vitals = CountingVitals()
            let sleeper = ScriptedSleep(remaining: 3)
            let store = MenuBarStore(vitals: vitals, devices: CountingDevices(), sleep: { [sleeper] in try await sleeper.sleep($0) })
            await store.run()
            #expect(sleeper.pauses == [.seconds(1), .seconds(2), .seconds(2), .seconds(2)])
            #expect(await vitals.calls == 4)
            #expect(store.freshSamples == 4)
            #expect(store.vitals != nil)
            #expect(!store.isSampling)
        }

        @Test("the CPU load shows from the second reading of each opening")
        func loadFromSecondReading() async {
            let sleeper = ScriptedSleep(remaining: 0)
            let store = MenuBarStore(vitals: CountingVitals(), devices: CountingDevices(), sleep: { [sleeper] in try await sleeper.sleep($0) })
            await store.run()                       // one reading, then the window went away
            #expect(store.freshSamples == 1)
            #expect(store.vitals?.cpu.load == 0.26)
            #expect(store.cpuLoad == nil)           // 재는 중

            sleeper.remaining = 1
            await store.run()                       // the next opening: two readings
            #expect(store.freshSamples == 2)
            #expect(store.cpuLoad == 0.26)

            sleeper.remaining = 0
            await store.run()                       // and again: the old load is not shown as this opening's
            #expect(store.cpuLoad == nil)
            #expect(store.vitals != nil)            // the last reading stays on screen meanwhile
        }

        @Test("cancelling the window's task stops the readings at once")
        func stopsOnCancel() async throws {
            let vitals = CountingVitals()
            let store = MenuBarStore(vitals: vitals, devices: CountingDevices(), sleep: { try await Task.sleep(for: .milliseconds(5 * $0.components.seconds)) })
            let task = Task { await store.run() }
            for _ in 0..<400 where store.freshSamples < 2 { try await Task.sleep(for: .milliseconds(5)) }
            #expect(store.freshSamples >= 2)
            #expect(store.isSampling)
            task.cancel()
            await task.value
            #expect(!store.isSampling)
            let stopped = await vitals.calls
            try await Task.sleep(for: .milliseconds(60))
            #expect(await vitals.calls == stopped)   // nothing samples while the window is hidden
        }

        @Test("a new opening's loop takes over from one still winding down")
        func overlappingOpenings() async throws {
            let store = MenuBarStore(vitals: CountingVitals(), devices: CountingDevices(), sleep: { try await Task.sleep(for: .milliseconds(5 * $0.components.seconds)) })
            let first = Task { await store.run() }
            for _ in 0..<400 where store.freshSamples < 1 { try await Task.sleep(for: .milliseconds(2)) }
            first.cancel()
            let second = Task { await store.run() }
            await first.value
            for _ in 0..<400 where store.freshSamples < 2 { try await Task.sleep(for: .milliseconds(2)) }
            #expect(store.isSampling)                // the old loop's end did not switch the new one off
            second.cancel()
            await second.value
            #expect(!store.isSampling)
        }

        @Test("a task cancelled before it starts reads nothing")
        func cancelledBeforeStart() async {
            let vitals = CountingVitals()
            let store = MenuBarStore(vitals: vitals, devices: CountingDevices())
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                await store.run()
            }
            await task.value
            #expect(await vitals.calls == 0)
            #expect(store.vitals == nil && !store.isSampling)
        }
    }
}

// MARK: - Connected devices

extension MenuBarTests {
    @Test("연결된 기기: a connected device under 20 % is a concern; 20 %, no reading or disconnected is not")
    func deviceBatteryConcern() {
        func concerns(_ devices: [ConnectedDevice]?) -> [MenuBarConcern] { MenuBarRules.concerns(Self.facts(devices: devices)) }
        #expect(concerns(ConnectedDevice.samples).isEmpty)
        #expect(concerns([Self.device("Magic Mouse", .mouse, 19)]) == [.deviceBattery])
        #expect(concerns([Self.device("Magic Mouse", .mouse, 20)]).isEmpty)
        #expect(concerns([Self.device("LT84 헤드셋", .headphones, nil)]).isEmpty)
        #expect(concerns([Self.device("Magic Mouse", .mouse, 5, connected: false)]).isEmpty)
        #expect(concerns(nil).isEmpty)
        // Two low devices are one concern.
        #expect(concerns([Self.device("A", .mouse, 3), Self.device("B", .keyboard, 4)]) == [.deviceBattery])
    }

    @Test("a low device battery is said plainly with the device's shape and no action, after the Mac's own battery")
    func deviceBatteryRecommendation() {
        let devices = [Self.device("Magic Keyboard", .keyboard, 15), Self.device("Magic Mouse", .mouse, 8)]
        let rec = MenuBarRules.recommendation(Self.facts(devices: devices), calendar: Self.calendar)
        #expect(rec.kind == .deviceBattery)
        #expect(rec.title == "Magic Mouse 배터리가 8 % 남았어요")
        #expect(rec.detail == "충전하거나 배터리를 바꿔 주세요")
        #expect(rec.symbol == "magicmouse")
        #expect(rec.action == nil && rec.actionTitle == nil)
        let mac = MenuBarRules.recommendation(
            Self.facts(vitals: Self.with { $0.battery = .init(percent: 12, state: .discharging) }, devices: devices),
            calendar: Self.calendar)
        #expect(mac.kind == .lowBattery)
        // Memory pressure (an actionable concern) comes first.
        let memory = MenuBarRules.recommendation(Self.facts(vitals: Self.with { $0.memory.pressure = .warning }, devices: devices),
                                                 calendar: Self.calendar)
        #expect(memory.kind == .memory)
    }

    @Test("연결된 기기 well: names and batteries, — without a battery, the low ones first, at most three")
    func devicesWell() {
        let well = MenuBarRules.devicesWell(ConnectedDevice.samples, reading: true)
        #expect(well.title == "연결된 기기")
        #expect(well.placeholder == nil && well.more == 0 && !well.warns)
        #expect(well.rows.map(\.name) == ["Magic Keyboard", "Magic Mouse", "LT84 헤드셋"])
        #expect(well.rows.map(\.battery) == ["100 %", "81 %", "—"])
        #expect(well.rows.map(\.symbol) == ["keyboard", "magicmouse", "headphones"])
        #expect(well.accessibilityValue == "Magic Keyboard 배터리 100 %, Magic Mouse 배터리 81 %, LT84 헤드셋 배터리 정보 없음")

        let many = ConnectedDevice.samples + [Self.device("AirPods Pro", .headphones, 12),
                                              Self.device("Magic Trackpad", .trackpad, 80),
                                              Self.device("Old Mouse", .mouse, 3, connected: false)]
        let crowded = MenuBarRules.devicesWell(many, reading: true)
        #expect(crowded.rows.map(\.name) == ["AirPods Pro", "Magic Keyboard", "Magic Mouse"])
        #expect(crowded.rows.first?.warns == true && crowded.warns)
        #expect(crowded.more == 2 && crowded.moreText == "외 2개")
        #expect(crowded.accessibilityValue.hasPrefix("AirPods Pro 배터리 12 %, 살펴볼 것"))
        #expect(crowded.accessibilityValue.hasSuffix("외 2개"))
    }

    @Test("연결된 기기 well: 읽는 중 before the first reading, — where nothing reads, 연결된 기기 없음 when none is connected")
    func devicesWellEmpty() {
        #expect(MenuBarRules.devicesWell(nil, reading: true).placeholder == "읽는 중")
        #expect(MenuBarRules.devicesWell(nil, reading: false).placeholder == "—")
        let none = MenuBarRules.devicesWell([Self.device("Magic Mouse", .mouse, 50, connected: false)], reading: true)
        #expect(none.placeholder == "연결된 기기 없음" && none.rows.isEmpty)
        #expect(MenuBarRules.devicesWell([], reading: false).accessibilityValue == "연결된 기기 없음")
    }

    @Test("every device kind has a shape")
    func deviceSymbols() {
        let symbols = ConnectedDevice.Kind.allCases.map(MenuBarText.deviceSymbol)
        #expect(Set(symbols).count == ConnectedDevice.Kind.allCases.count)
        #expect(MenuBarText.deviceSymbol(.trackpad) == "rectangle.and.hand.point.up.left")
    }

    @Test("the window's device reading reaches the facts; the preview shows it, else its own reading")
    func devicesFacts() async {
        let world = FakeWorld()
        let model = AppModel(services: .fake(world: world), mode: .fake, defaults: TestDefaults.suite("menubar"))
        #expect(MenuBarFacts(model: model, vitals: nil, cpuLoad: nil, now: Self.now).devices == nil)
        let taken = await model.menuBar.previewDevices()
        #expect(taken == ConnectedDevice.samples && model.menuBar.devices == nil)     // the preview keeps nothing
        #expect(MenuBarFacts(previewOf: model, taken: nil, takenDevices: taken, now: Self.now).devices == taken)

        let sleeper = ScriptedSleep(remaining: 0)
        let store = MenuBarStore(vitals: FakeSystemVitals(world: world), devices: FakeConnectedDevices(world: world),
                                 sleep: { [sleeper] in try await sleeper.sleep($0) })
        await store.run()
        #expect(store.devices == ConnectedDevice.samples)
        world.setConnectedDevices([])
        #expect(await store.previewDevices() == ConnectedDevice.samples)                // the window's reading wins
    }
}

extension MenuBarTests.Sampling {
    @Test("the devices are read with the first reading, then once 10 s of pauses have passed")
    func devicesCadence() async {
        let devices = CountingDevices()
        let sleeper = ScriptedSleep(remaining: 5)
        let store = MenuBarStore(vitals: CountingVitals(), devices: devices, sleep: { [sleeper] in try await sleeper.sleep($0) })
        await store.run()                           // pauses 1 + 2 + 2 + 2 + 2 = 9 s
        #expect(await devices.calls == 1)
        #expect(store.devices == ConnectedDevice.samples)

        sleeper.remaining = 6
        await store.run()                           // 1 + 2 × 5 = 11 s: the second reading
        #expect(await devices.calls == 3)
        #expect(sleeper.pauses.count == 13)
    }

    @Test("a task cancelled before it starts reads no devices")
    func devicesNotReadWhenCancelled() async {
        let devices = CountingDevices()
        let store = MenuBarStore(vitals: CountingVitals(), devices: devices)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await store.run()
        }
        await task.value
        #expect(await devices.calls == 0)
        #expect(store.devices == nil)
    }
}
