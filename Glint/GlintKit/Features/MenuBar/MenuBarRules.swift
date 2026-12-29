// GlintFeatures · MenuBarRules: what the menu bar window says about the Mac (DESIGN.md §10.14), as pure functions over
// one reading of SystemVitals and the few store facts the window shows: the verdict (살펴볼 것 N개 / 좋아요), the one
// recommendation (오늘의 제안), and the words of every well. No clock, no store, no SwiftUI: MenuBarTests reads them.
import Foundation
import GlintCore
import SystemConfiguration

/// Everything the window's verdict, recommendation and wells read, at one moment.
struct MenuBarFacts: Equatable {
    /// The newest reading; nil before the window's first one.
    var vitals: SystemVitals?
    /// The CPU load to show: nil until the second reading of this opening (MenuBarStore.cpuLoad).
    var cpuLoad: Double?
    /// The start-up disk's free bytes and its total (used + purgeable + free, as the sidebar footer adds it); nil while
    /// the volumes load or when the disk cannot be read.
    var freeBytes: ByteCount?
    var purgeableBytes: ByteCount?
    var totalBytes: ByteCount?
    /// 성능's rows worth a look (removable broken login items + local snapshots): the sidebar badge's count.
    var brokenLoginItems = 0
    var localSnapshots = 0
    /// When the newest checkup (점검) finished; nil if there never was one.
    var lastCheckup: Date?
    var now: Date
    /// The user's Trash as AlertsStore last sized it; nil before the first sizing.
    var trash: TrashReading?
    /// The Trash is being sized and there is no reading yet to show.
    var measuringTrash = false
    /// 설정 › 알림's thresholds (decimal GB): free space under the first and a Trash over the second are concerns.
    var lowSpaceThresholdGB = SettingsDefaults.lowSpaceThresholdGB
    var trashThresholdGB = SettingsDefaults.trashSizeThresholdGB
    /// The paired Bluetooth devices as the window last read them; nil before the first reading.
    var devices: [ConnectedDevice]?

    var performanceAttention: Int { brokenLoginItems + localSnapshots }
}

/// One thing worth a look, each counted once in the verdict (§10.14).
enum MenuBarConcern: CaseIterable, Equatable, Sendable {
    case lowDisk, trashFull, memoryPressure, thermal, lowBattery, deviceBattery, offline, performance
}

/// The header's one line: always a shape and a word, never colour alone (§3).
enum MenuBarVerdict: Equatable, Sendable {
    case good
    case attention(Int)

    var title: String {
        switch self {
        case .good: L("좋아요", "Good")
        case .attention(let count): L("살펴볼 것 \(RecordText.count(count))개", "\(RecordText.count(count)) to review")
        }
    }

    var symbol: String {
        switch self {
        case .good: "checkmark.circle.fill"
        case .attention: "exclamationmark.circle.fill"
        }
    }

    var isGood: Bool { self == .good }
}

/// 오늘의 제안: one thing, the most useful first. Its action only opens the main window (or starts a checkup scan, which
/// deletes nothing): nothing in the menu bar window deletes anything.
struct MenuBarRecommendation: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case performance, lowDisk, trash, checkup, memory, thermal, lowBattery, deviceBattery, offline, allGood
    }

    enum Action: Equatable, Sendable {
        /// Opens the main window on that module.
        case open(Module)
        /// Opens the main window on 정리's review of the Trash (nothing is selected or deleted).
        case reviewTrash
        /// Opens the main window on 점검 and starts the checkup scan.
        case startCheckup
        /// Opens the main window with 기록.
        case showHistory
    }

    var kind: Kind
    var symbol: String
    var title: String
    var detail: String
    /// nil for a concern Glint cannot act on (heat, a low battery, no network): the panel then only says it.
    var action: Action?
    var actionTitle: String?

    /// What VoiceOver hears as the action's hint: the recommendation itself.
    var sentence: String { "\(title). \(detail)" }
}

/// 연결된 기기: up to three connected devices (name and battery), or one line saying why there are none.
struct MenuBarDevicesWell: Equatable, Sendable {
    struct Row: Equatable, Sendable, Identifiable {
        var id: String
        var symbol: String
        var name: String
        /// "81 %", or "—" when the device reports no battery.
        var battery: String
        /// Under 20 %: the battery draws exclamationmark.circle.fill in warningText.
        var warns: Bool

        var accessibilityText: String {
            let level = battery == "—" ? L("배터리 정보 없음", "Battery data unavailable") : L("배터리 \(battery)", "Battery \(battery)")
            return "\(name) \(level)" + (warns ? L(", 살펴볼 것", ", needs review") : "")
        }
    }

    var title = L("연결된 기기", "Connected devices")
    var rows: [Row]
    /// Shown instead of rows: "연결된 기기 없음", "읽는 중" or "—".
    var placeholder: String?
    /// Connected devices beyond the rows ("외 2개").
    var more = 0

    var warns: Bool { rows.contains(where: \.warns) }
    var moreText: String? { more > 0 ? L("외 \(RecordText.count(more))개", "and \(RecordText.count(more)) more") : nil }

    /// One VoiceOver value for the whole well.
    var accessibilityValue: String {
        if let placeholder { return placeholder }
        return (rows.map(\.accessibilityText) + [moreText].compactMap { $0 }).joined(separator: ", ")
    }
}

/// A well's words: title, value and the line(s) under it, and which line carries the warning shape.
struct MenuBarWellText: Equatable, Sendable {
    var title: String
    var value: String
    var captions: [String]
    /// The value line draws exclamationmark.circle.fill in warningText (a concern this well shows).
    var valueWarns = false
    /// The first caption line does (the CPU well's heat).
    var captionWarns = false

    var warns: Bool { valueWarns || captionWarns }

    /// One VoiceOver value for the whole well (§10.14: each well is one element), the concern said in words.
    var accessibilityValue: String {
        (([value] + captions) + (warns ? [L("살펴볼 것", "Review")] : [])).joined(separator: ", ")
    }
}

enum MenuBarRules {
    /// A battery under this percent, running on the battery, is a concern.
    static let lowBatteryPercent = 20
    /// A checkup this many days old (or none) is recommendation 4.
    static let staleCheckupDays = 7

    // MARK: Concerns

    /// Free space under 설정 › 알림's threshold: the same rule as the low-space notice (AlertRules).
    static func isLowDisk(free: ByteCount?, thresholdGB: Int) -> Bool {
        guard let free else { return false }
        return AlertRules.isLowSpace(free: free, thresholdGB: thresholdGB)
    }

    /// A Trash over 설정 › 알림's threshold: the same rule as the Trash-size notice. A Trash that cannot be read is no
    /// concern (nothing is guessed).
    static func isTrashFull(_ trash: TrashReading?, thresholdGB: Int) -> Bool {
        guard let bytes = trash?.bytes else { return false }
        return AlertRules.isTrashOver(bytes: bytes, thresholdGB: thresholdGB)
    }

    /// Memory pressure warning or critical (the kernel's level, as Activity Monitor shows it).
    static func isMemoryTight(_ memory: SystemVitals.Memory) -> Bool { memory.pressure != .normal }

    /// Thermal state serious or critical: macOS is slowing the Mac down to cool it.
    static func isHot(_ thermal: SystemVitals.Thermal) -> Bool { thermal == .serious || thermal == .critical }

    /// Under 20 % while running on the battery (a low battery on the charger is filling).
    static func isLowBattery(_ battery: SystemVitals.Battery?) -> Bool {
        guard let battery else { return false }
        return battery.state == .discharging && battery.percent < lowBatteryPercent
    }

    static func isOffline(_ network: SystemVitals.Network) -> Bool { network == .disconnected }

    /// A connected device reporting under 20 %. A device that reports no battery is no concern (nothing is guessed).
    static func isDeviceBatteryLow(_ device: ConnectedDevice) -> Bool {
        guard device.isConnected, let percent = device.batteryPercent else { return false }
        return percent < lowBatteryPercent
    }

    /// The connected devices under 20 %, lowest first.
    static func lowDevices(_ devices: [ConnectedDevice]?) -> [ConnectedDevice] {
        (devices ?? []).filter(isDeviceBatteryLow).sorted { ($0.batteryPercent ?? 0) < ($1.batteryPercent ?? 0) }
    }

    /// Every concern right now, in the verdict's order. Vitals not read yet say nothing (no concern is guessed).
    static func concerns(_ facts: MenuBarFacts) -> [MenuBarConcern] {
        var found: [MenuBarConcern] = []
        if isLowDisk(free: facts.freeBytes, thresholdGB: facts.lowSpaceThresholdGB) { found.append(.lowDisk) }
        if isTrashFull(facts.trash, thresholdGB: facts.trashThresholdGB) { found.append(.trashFull) }
        if let vitals = facts.vitals {
            if isMemoryTight(vitals.memory) { found.append(.memoryPressure) }
            if isHot(vitals.cpu.thermal) { found.append(.thermal) }
            if isLowBattery(vitals.battery) { found.append(.lowBattery) }
        }
        if !lowDevices(facts.devices).isEmpty { found.append(.deviceBattery) }
        if let vitals = facts.vitals, isOffline(vitals.network) { found.append(.offline) }
        if facts.performanceAttention > 0 { found.append(.performance) }
        return found
    }

    static func verdict(_ facts: MenuBarFacts) -> MenuBarVerdict {
        let count = concerns(facts).count
        return count == 0 ? .good : .attention(count)
    }

    // MARK: Recommendation

    /// Whole calendar days from `date` to `now` (0 = today), never negative: RecordText's, so the menu bar and 기록
    /// count a day the same way.
    static func daysSince(_ date: Date, now: Date, calendar: Calendar = .current) -> Int {
        RecordText.daysSince(date, now: now, calendar: calendar)
    }

    /// "오늘", "어제", "3일 전" (RecordText.relativeDays).
    static func relativeDays(_ days: Int) -> String { RecordText.relativeDays(days) }

    /// Active thermal throttling, critical memory pressure or a low battery defer a routine scan prompt.
    /// The one recommendation, by priority (§10.14): 1 성능's rows worth a look 2 free space under 설정 › 알림's threshold
    /// 3 a Trash over its threshold 4 the last checkup 7 days old or more (or none) 5 memory pressure. A concern none of those covers (heat, a low battery on the
    /// battery, a connected device under 20 %, no network) is said plainly with no action, so the panel never says "다 좋아요" under a verdict that
    /// counts something; 6 "다 좋아요" only when nothing is worth a look and the last checkup is recent.
    static func recommendation(_ facts: MenuBarFacts, calendar: Calendar = .current) -> MenuBarRecommendation {
        let concerns = concerns(facts)
        let days = facts.lastCheckup.map { daysSince($0, now: facts.now, calendar: calendar) }

        if facts.performanceAttention > 0 {
            return MenuBarRecommendation(
                kind: .performance, symbol: Module.performance.symbol,
                title: L("성능에서 살펴볼 항목이 \(RecordText.count(facts.performanceAttention))개 있어요", "\(RecordText.count(facts.performanceAttention)) items to review in Performance"),
                detail: PerformanceCopy.attentionBreakdown(broken: facts.brokenLoginItems, snapshots: facts.localSnapshots),
                action: .open(.performance), actionTitle: L("성능 보기", "View Performance"))
        }
        if concerns.contains(.lowDisk), let free = facts.freeBytes {
            return MenuBarRecommendation(
                kind: .lowDisk, symbol: Module.clutter.symbol,
                title: L("남은 공간이 \(MenuBarText.bytes(free))뿐이에요", "Only \(MenuBarText.bytes(free)) free"),
                detail: L("큰 파일과 오래된 파일부터 살펴보세요", "Start with large and old files"),
                action: .open(.clutter), actionTitle: L("잡동사니 보기", "View Clutter"))
        }
        if concerns.contains(.trashFull), let bytes = facts.trash?.bytes {
            return MenuBarRecommendation(
                kind: .trash, symbol: "trash",
                title: L("휴지통이 \(MenuBarText.bytes(bytes))예요", "Trash contains \(MenuBarText.bytes(bytes))"),
                detail: L("비울지 정리에서 확인해 보세요", "Review in Cleanup before emptying"),
                action: .reviewTrash, actionTitle: L("휴지통 비우기 확인", "Review Trash"))
        }
        let deferScan = concerns.contains(.thermal) || concerns.contains(.lowBattery)
            || facts.vitals?.memory.pressure == .critical
        if !deferScan, days.map({ $0 >= staleCheckupDays }) ?? true {
            return MenuBarRecommendation(
                kind: .checkup, symbol: Module.checkup.symbol,
                title: days.map { L("마지막 점검이 \(RecordText.count($0))일 전이에요", "Last checkup was \(RecordText.count($0)) days ago") } ?? L("아직 점검한 적이 없어요", "No checkups yet"),
                detail: L("확인하기 전에는 아무것도 지우지 않아요", "Nothing is removed without your approval"),
                action: .startCheckup, actionTitle: L("점검 시작", "Start Checkup"))
        }
        if concerns.contains(.memoryPressure) {
            return MenuBarRecommendation(
                kind: .memory, symbol: "memorychip",
                title: L("메모리가 빠듯해요", "Memory is under pressure"), detail: L("무거운 앱을 닫아 보세요", "Try closing demanding apps"),
                action: .open(.performance), actionTitle: L("성능 보기", "View Performance"))
        }
        if concerns.contains(.thermal) {
            return MenuBarRecommendation(kind: .thermal, symbol: "thermometer.high",
                                         title: L("Mac이 뜨거워요", "Your Mac is hot"), detail: L("무거운 작업을 잠시 멈추면 빨리 식어요", "Pause intensive work to help your Mac cool down"))
        }
        if concerns.contains(.lowBattery), let battery = facts.vitals?.battery {
            return MenuBarRecommendation(kind: .lowBattery, symbol: "battery.25percent",
                                         title: L("배터리가 \(MenuBarText.percent(battery.percent)) 남았어요", "\(MenuBarText.percent(battery.percent)) battery left"),
                                         detail: L("전원을 연결해 주세요", "Connect to power"))
        }
        if concerns.contains(.deviceBattery), let device = lowDevices(facts.devices).first, let percent = device.batteryPercent {
            return MenuBarRecommendation(kind: .deviceBattery, symbol: MenuBarText.deviceSymbol(device.kind),
                                         title: L("\(device.name) 배터리가 \(MenuBarText.percent(percent)) 남았어요", "\(device.name) has \(MenuBarText.percent(percent)) battery left"),
                                         detail: L("충전하거나 배터리를 바꿔 주세요", "Charge or replace the battery"))
        }
        if concerns.contains(.offline) {
            return MenuBarRecommendation(kind: .offline, symbol: "wifi.slash",
                                         title: L("네트워크에 연결되어 있지 않아요", "No network connection"), detail: L("Wi-Fi나 케이블을 확인해 주세요", "Check Wi-Fi or your cable"))
        }
        return MenuBarRecommendation(
            kind: .allGood, symbol: "checkmark.circle",
            title: L("다 좋아요", "All good"), detail: L("마지막 점검 \(relativeDays(days ?? 0))", "Last checkup \(relativeDays(days ?? 0))"),
            action: .showHistory, actionTitle: L("기록 보기", "View History"))
    }

    // MARK: Wells

    /// 디스크: free space, the purgeable part, and the low-space warning. `free == nil`: still loading or unreadable.
    static func diskWell(free: ByteCount?, purgeable: ByteCount?, thresholdGB: Int, unreadable: Bool = false) -> MenuBarWellText {
        guard let free else {
            return MenuBarWellText(title: L("디스크", "Disk"), value: L("여유 —", "Free —"), captions: [unreadable ? L("읽지 못했어요", "Unreadable") : L("정리 가능 —", "Purgeable —")])
        }
        return MenuBarWellText(title: L("디스크", "Disk"), value: L("여유 \(MenuBarText.bytes(free))", "Free \(MenuBarText.bytes(free))"),
                               captions: [L("정리 가능 \(MenuBarText.bytes(purgeable ?? 0))", "Purgeable \(MenuBarText.bytes(purgeable ?? 0))")],
                               valueWarns: isLowDisk(free: free, thresholdGB: thresholdGB))
    }

    /// 휴지통: its size and item count; "—" while the first sizing runs; without Full Disk Access it says so instead
    /// of a number. Over the threshold, the value warns.
    static func trashWell(_ trash: TrashReading?, measuring: Bool, thresholdGB: Int) -> MenuBarWellText {
        guard let trash else {
            return MenuBarWellText(title: L("휴지통", "Trash"), value: "—", captions: [measuring ? L("읽는 중", "Reading") : L("항목 —", "Items —")])
        }
        switch trash.outcome {
        case .measured(let bytes, let count, let truncated):
            let items = L("항목 \(RecordText.count(count))개", "\(RecordText.count(count)) items") + (truncated ? L(" 이상", " or more") : "")
            return MenuBarWellText(title: L("휴지통", "Trash"), value: MenuBarText.bytes(bytes), captions: [items],
                                   valueWarns: isTrashFull(trash, thresholdGB: thresholdGB))
        case .needsFullDiskAccess:
            return MenuBarWellText(title: L("휴지통", "Trash"), value: "—", captions: [L("전체 디스크 접근 필요", "Full Disk Access required")])
        case .unreadable:
            return MenuBarWellText(title: L("휴지통", "Trash"), value: "—", captions: [L("읽지 못했어요", "Unreadable")])
        }
    }

    /// The most devices the well lists; the rest are counted ("외 N개").
    static let maxDeviceRows = 3

    /// 연결된 기기: the connected devices, the low ones first (so a low battery is never hidden behind the limit), then
    /// in the provider's order; "읽는 중" before the window's first reading ("—" where nothing is reading), "연결된 기기
    /// 없음" when none is connected.
    static func devicesWell(_ devices: [ConnectedDevice]?, reading: Bool) -> MenuBarDevicesWell {
        guard let devices else { return MenuBarDevicesWell(rows: [], placeholder: reading ? L("읽는 중", "Reading") : "—") }
        let connected = devices.filter(\.isConnected)
        guard !connected.isEmpty else { return MenuBarDevicesWell(rows: [], placeholder: L("연결된 기기 없음", "No connected devices")) }
        let low = lowDevices(connected)
        let ordered = low + connected.filter { device in !low.contains { $0.id == device.id } }
        let rows = ordered.prefix(maxDeviceRows).map { device in
            MenuBarDevicesWell.Row(id: device.id, symbol: MenuBarText.deviceSymbol(device.kind), name: device.name,
                                   battery: device.batteryPercent.map(MenuBarText.percent) ?? "—",
                                   warns: isDeviceBatteryLow(device))
        }
        return MenuBarDevicesWell(rows: Array(rows), more: max(connected.count - maxDeviceRows, 0))
    }

    /// 메모리: the pressure in words, then how much is in use, in the binary gigabytes the Mac itself shows.
    static func memoryWell(_ memory: SystemVitals.Memory?) -> MenuBarWellText {
        guard let memory else { return MenuBarWellText(title: L("메모리", "Memory"), value: L("압력 —", "Pressure —"), captions: ["—", "—"]) }
        return MenuBarWellText(title: L("메모리", "Memory"), value: L("압력 \(MenuBarText.pressure(memory.pressure))", "Pressure \(MenuBarText.pressure(memory.pressure))"),
                               captions: [L("\(MenuBarText.percent(fraction: memory.usedFraction)) 사용", "\(MenuBarText.percent(fraction: memory.usedFraction)) used"),
                                          L("\(MenuBarText.memory(memory.totalBytes)) 중 \(MenuBarText.memory(memory.usedBytes))", "\(MenuBarText.memory(memory.usedBytes)) of \(MenuBarText.memory(memory.totalBytes))")],
                               valueWarns: isMemoryTight(memory))
    }

    /// 배터리: the percent and what the charger is doing; a Mac without a battery says it runs on power.
    static func batteryWell(_ battery: SystemVitals.Battery?, read: Bool) -> MenuBarWellText {
        guard read else { return MenuBarWellText(title: L("배터리", "Battery"), value: "—", captions: ["—"]) }
        guard let battery else { return MenuBarWellText(title: L("배터리", "Battery"), value: L("전원 연결", "Plugged in"), captions: [L("데스크톱", "Desktop")]) }
        return MenuBarWellText(title: L("배터리", "Battery"), value: MenuBarText.percent(battery.percent),
                               captions: [MenuBarText.batteryState(battery.state)], valueWarns: isLowBattery(battery))
    }

    /// CPU: the load from the window's second reading on, and the thermal state in words. Without a load: "재는 중"
    /// while readings are being taken (the window), "부하 —" where none are (Settings' preview, the window closed).
    static func cpuWell(load: Double?, thermal: SystemVitals.Thermal?, measuring: Bool = true) -> MenuBarWellText {
        MenuBarWellText(title: "CPU",
                        value: load.map { L("부하 \(MenuBarText.percent(fraction: $0))", "Load \(MenuBarText.percent(fraction: $0))") } ?? (measuring ? L("재는 중", "Measuring") : L("부하 —", "Load —")),
                        captions: [thermal.map { L("열 상태 \(MenuBarText.thermal($0))", "Thermal \(MenuBarText.thermal($0))") } ?? L("열 상태 —", "Thermal —")],
                        captionWarns: thermal.map(isHot) ?? false)
    }
}

/// The window's words for raw readings.
enum MenuBarText {
    /// "보통 / 높음 / 심각".
    static func pressure(_ pressure: SystemVitals.MemoryPressure) -> String {
        switch pressure {
        case .normal: L("보통", "Medium")
        case .warning: L("높음", "High")
        case .critical: L("심각", "Critical")
        }
    }

    /// "정상 / 약간 따뜻함 / 뜨거움 / 매우 뜨거움" (ProcessInfo.thermalState: no public API gives a temperature).
    static func thermal(_ thermal: SystemVitals.Thermal) -> String {
        switch thermal {
        case .nominal: L("정상", "Normal")
        case .fair: L("약간 따뜻함", "Warm")
        case .serious: L("뜨거움", "Hot")
        case .critical: L("매우 뜨거움", "Very hot")
        }
    }

    static func powerIcon(_ vitals: SystemVitals?) -> String {
        guard let vitals else { return "bolt" }
        guard let battery = vitals.battery else { return "powerplug" }
        if battery.state == .charging { return "battery.100percent.bolt" }
        switch battery.percent {
        case ...10: return "battery.0percent"
        case ...37: return "battery.25percent"
        case ...62: return "battery.50percent"
        case ...87: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    static func batteryState(_ state: SystemVitals.BatteryState) -> String {
        switch state {
        case .charged: L("충전 완료", "Fully charged")
        case .charging: L("충전 중", "Charging")
        case .discharging: L("배터리 사용 중", "On battery")
        case .acPower: L("전원 연결", "Plugged in")
        }
    }

    /// The network line: symbol, words, and whether it is a concern (no connection).
    static func network(_ network: SystemVitals.Network?) -> (symbol: String, words: String, warns: Bool) {
        switch network {
        case nil: ("network", L("네트워크 —", "Network —"), false)
        case .connected(.wifi): ("wifi", L("Wi-Fi 연결됨", "Wi-Fi connected"), false)
        case .connected(.wired): ("cable.connector", L("유선 연결됨", "Ethernet connected"), false)
        case .connected(.cellular): ("antenna.radiowaves.left.and.right", L("셀룰러", "Cellular"), false)
        case .connected(.other): ("network", L("네트워크 연결됨", "Network connected"), false)
        case .disconnected: ("wifi.slash", L("연결 없음", "Offline"), true)
        }
    }

    /// The device's shape in the well and the recommendation.
    static func deviceSymbol(_ kind: ConnectedDevice.Kind) -> String {
        switch kind {
        case .mouse: "magicmouse"
        case .keyboard: "keyboard"
        case .trackpad: "rectangle.and.hand.point.up.left"
        case .headphones: "headphones"
        case .speaker: "hifispeaker"
        case .watch: "applewatch"
        case .phone: "iphone"
        case .other: "dot.radiowaves.left.and.right"
        }
    }

    /// "47 %" (a space before the unit, §12.1), from 0...1: RecordText's spelling.
    static func percent(fraction: Double) -> String { RecordText.percent(fraction: fraction) }

    static func percent(_ value: Int) -> String { RecordText.percent(value) }

    /// A byte count the way the sidebar footer writes it (ByteCountText, decimal units), so the two never disagree.
    static func bytes(_ bytes: ByteCount) -> String { ByteCountText.gigabytes(ShellSidebar.gb(bytes)) }

    /// Memory in the binary gigabytes "이 Mac에 관하여" and Activity Monitor show (a 64 GB Mac is 68.7 decimal GB):
    /// whole gigabytes from 10 GB or on a whole value, one decimal below ("64 GB", "30 GB", "5.2 GB").
    static func memory(_ bytes: ByteCount) -> String {
        let gb = Double(max(bytes, 0)) / 1_073_741_824
        let whole = gb >= 10 || abs(gb - gb.rounded()) < 0.05
        return (whole ? String(Int(gb.rounded())) : String(format: "%.1f", gb)) + " GB"
    }

    /// The Mac's name for the header: the fake world's laptop on fake data (captures never show the real Mac's name),
    /// the computer name from Sharing settings otherwise. Read once, from the local configuration store
    /// (SCDynamicStoreCopyComputerName): no name resolution, so the first opening never waits on the network
    /// (Host.current() can).
    static func macName(mode: AppLaunch.Mode) -> String {
        mode == .fake ? "MacBook Pro" : liveMacName
    }

    private static let liveMacName: String = {
        guard let name = SCDynamicStoreCopyComputerName(nil, nil) as String?, !name.isEmpty else { return "Mac" }
        return name
    }()
}

extension MenuBarFacts {
    /// The facts as the app's stores hold them now: the same free space as the sidebar footer, 성능's badge count
    /// (split into its two kinds), and the newest 점검 from last-scans.json.
    init(model: AppModel, vitals: SystemVitals?, cpuLoad: Double?, now: Date) {
        self.vitals = vitals
        self.cpuLoad = cpuLoad
        self.now = now
        if case .ready(_, let usage) = model.diskStatus {
            freeBytes = usage.free
            purgeableBytes = usage.purgeable
            totalBytes = usage.used + usage.purgeable + usage.free
        }
        let performance = model.performance
        let attention = performance.attentionCount
        brokenLoginItems = attention > 0 ? performance.remainingBrokenItems.count : 0
        localSnapshots = attention - brokenLoginItems
        lastCheckup = model.checkup.lastScans.filter { $0.module == .checkup }.map(\.finishedAt).max()
        trash = model.alerts.trashReading
        measuringTrash = model.alerts.isMeasuringTrash
        lowSpaceThresholdGB = model.settings.lowSpaceThresholdGB
        trashThresholdGB = model.settings.trashSizeThresholdGB
        devices = model.menuBar.devices
    }

    /// Settings' preview: what the window would show now, never a number of its own (§12.2: the same quantity is the
    /// same number on every screen). The vitals are the window's newest reading, else the one reading the preview took
    /// (`taken`, nil until it lands: the wells say "—"). The CPU load is the one the window measured. A fresh live
    /// reading's load is a delta over however long it has been since the window's last reading, so it is never shown;
    /// the fake world's readings carry no delta (the window shows that same load), so on fake data it is.
    init(previewOf model: AppModel, taken: SystemVitals?, takenDevices: [ConnectedDevice]? = nil, now: Date) {
        let window = model.menuBar
        let vitals = window.vitals ?? taken
        let load = window.cpuLoad ?? (model.mode == .fake ? vitals?.cpu.load : nil)
        self.init(model: model, vitals: vitals, cpuLoad: load, now: now)
        devices = window.devices ?? takenDevices
    }
}
