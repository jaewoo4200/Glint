// GlintFeatures · MenuBarStore: the menu bar window's live readings (DESIGN.md §10.14). One per app (AppModel.menuBar).
// The window runs `run()` while it is on screen: two readings a second apart (the CPU load is a delta, so the second
// one is the first that says anything), then one every 2 s until the window goes away. Nothing samples while it is
// hidden; the last reading stays for the next opening to show until its own first reading lands. Settings' preview
// takes at most one reading per showing (`previewReading()`), and only when the window has none. The connected
// Bluetooth devices are read in the same loop but only every 10 s (the first reading of an opening, then once 10 s of
// pauses have passed): the radio and the registry are slower to change and dearer to read than the vitals.
import Foundation
import GlintCore
import Observation

@Observable
public final class MenuBarStore {
    /// The newest reading; nil until the window has been on screen once.
    public private(set) var vitals: SystemVitals?
    /// Readings taken since the window last appeared. The first reading of an opening is a delta against one taken
    /// before the window was hidden, so its CPU load is not shown.
    public private(set) var freshSamples = 0
    private(set) var history: [SystemVitals] = []
    /// The sampling loop is running (the window is on screen).
    public private(set) var isSampling = false
    /// The newest reading of the paired Bluetooth devices; nil until the window has read them once.
    public private(set) var devices: [ConnectedDevice]?

    /// The pause between the first two readings, then between every later one.
    static let firstInterval: Duration = .seconds(1)
    static let interval: Duration = .seconds(2)
    /// The pause between two readings of the connected devices, at least.
    static let devicesInterval: Duration = .seconds(10)

    @ObservationIgnored private let provider: any SystemVitalsProviding
    @ObservationIgnored private let devicesProvider: any ConnectedDevicesProviding
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    /// Bumped by every `run()`: a loop cancelled while another has already started writes nothing more.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var visiblePanels: Set<UUID> = []
    @ObservationIgnored private var samplingTask: Task<Void, Never>?

    /// - Parameter sleep: the pause between readings (tests script it); throwing ends the loop like a cancellation.
    public init(vitals: any SystemVitalsProviding, devices: any ConnectedDevicesProviding,
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        provider = vitals
        devicesProvider = devices
        self.sleep = sleep
    }

    /// The CPU load to show: from the second reading of this opening on (nil = "재는 중").
    public var cpuLoad: Double? { freshSamples >= 2 ? vitals?.cpu.load : nil }

    /// Settings' preview: the window's newest reading if it has one, otherwise one fresh reading. Never a loop, and
    /// the reading is not kept: `vitals`, `freshSamples` and `cpuLoad` stay the window's own.
    public func previewReading() async -> SystemVitals {
        if let vitals { return vitals }
        return await provider.sample()
    }

    /// Settings' preview: the window's newest device reading if it has one, otherwise one fresh reading (not kept).
    public func previewDevices() async -> [ConnectedDevice] {
        if let devices { return devices }
        return await devicesProvider.devices()
    }

    /// AppKit can send several visibility events for one presentation. Only the first visible
    /// surface starts a sampler, and closing a popover must leave a visible status window updating.
    func setPanel(_ id: UUID, visible: Bool) {
        if visible {
            guard visiblePanels.insert(id).inserted, visiblePanels.count == 1 else { return }
            samplingTask = Task { [weak self] in await self?.run() }
        } else {
            guard visiblePanels.remove(id) != nil, visiblePanels.isEmpty else { return }
            samplingTask?.cancel()
            samplingTask = nil
        }
    }

    /// A rapid reopening may start a new loop before the cancelled one finishes.
    public func run() async {
        guard !Task.isCancelled else { return }
        generation += 1
        let mine = generation
        freshSamples = 0
        history.removeAll(keepingCapacity: true)
        isSampling = true
        Log.app.debug("menu bar: vitals sampling on")
        defer {
            if generation == mine {
                isSampling = false
                Log.app.debug("menu bar: vitals sampling off")
            }
        }
        await take(mine)
        await takeDevices(mine)
        var pause = Self.firstInterval
        var sinceDevices: Duration = .zero
        while !Task.isCancelled, generation == mine {
            do { try await sleep(pause) } catch { return }
            guard !Task.isCancelled, generation == mine else { return }
            await take(mine)
            sinceDevices += pause
            if sinceDevices >= Self.devicesInterval {
                sinceDevices = .zero
                await takeDevices(mine)
            }
            let process = ProcessInfo.processInfo
            pause = process.isLowPowerModeEnabled || process.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
                ? Self.interval * 2 : Self.interval
        }
    }

    private func takeDevices(_ mine: Int) async {
        let reading = await devicesProvider.devices()
        guard !Task.isCancelled, generation == mine else { return }
        devices = reading
    }

    private func take(_ mine: Int) async {
        let reading = await provider.sample()
        guard !Task.isCancelled, generation == mine else { return }
        var current = reading
        if freshSamples == 0 { current.rates = nil; current.cpu.load = nil }
        history.append(current)
        if history.count > 30 { history.removeFirst() }
        vitals = reading
        freshSamples += 1
    }
}
