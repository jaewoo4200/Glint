// GlintCore platform · ToolOutputParser: pure parsers for the read-only tool listings ToolRunner reads (simctl JSON,
// launchctl print, tmutil, brew and docker dry runs). No process is started here, so tests feed them fixtures.
import Foundation

public enum ToolOutputParser {
    /// One device from `simctl list -j devices`, with the on-disk size simctl reports (Xcode 15+), if any.
    public struct DeviceRow: Sendable, Hashable {
        public var device: SimulatorDevice
        /// dataPathSize + logPathSize.
        public var dataBytes: ByteCount?

        public init(device: SimulatorDevice, dataBytes: ByteCount? = nil) {
            self.device = device
            self.dataBytes = dataBytes
        }
    }

    /// One runtime disk image from `simctl runtime list -j`. `device.id` and `device.runtime` are the image
    /// identifier (what `simctl runtime delete` takes); `device.state` is "usable" or "unusable".
    public struct RuntimeRow: Sendable, Hashable {
        public var device: SimulatorDevice
        /// simctl's own state string ("Ready", "Unusable", ...).
        public var rawState: String
        public var deletable: Bool
        public var sizeBytes: ByteCount?
        /// The runtime this image provides ("com.apple.CoreSimulator.SimRuntime.iOS-17-2").
        public var runtimeIdentifier: String?

        public init(device: SimulatorDevice, rawState: String, deletable: Bool, sizeBytes: ByteCount? = nil,
                    runtimeIdentifier: String? = nil) {
            self.device = device
            self.rawState = rawState
            self.deletable = deletable
            self.sizeBytes = sizeBytes
            self.runtimeIdentifier = runtimeIdentifier
        }

        public var isUnusable: Bool { device.state == RuntimeState.unusable }
    }

    public enum RuntimeState {
        public static let usable = "usable"
        public static let unusable = "unusable"
    }

    // MARK: simctl

    /// `simctl list -j devices` (also `--set previews`). Rows sorted by runtime, name, UDID.
    public static func simctlDevices(_ data: Data) throws(GlintError) -> [DeviceRow] {
        guard let root = jsonObject(data) as? [String: Any], let byRuntime = root["devices"] as? [String: Any] else {
            throw unparseable("simctl list -j devices")
        }
        var rows: [DeviceRow] = []
        for (runtime, value) in byRuntime {
            guard let list = value as? [[String: Any]] else { continue }
            for entry in list {
                guard let udid = entry["udid"] as? String, !udid.isEmpty else { continue }
                let available: Bool
                if let flag = entry["isAvailable"] as? Bool {
                    available = flag
                } else if let legacy = entry["availability"] as? String {   // Xcode 10: "(available)" / "(unavailable, ...)"
                    available = !legacy.lowercased().contains("unavailable")
                } else {
                    available = true   // unknown: never offered as "unavailable"
                }
                let sizes = [entry["dataPathSize"], entry["logPathSize"]].compactMap { ($0 as? NSNumber)?.int64Value }
                rows.append(DeviceRow(
                    device: SimulatorDevice(id: udid, name: entry["name"] as? String ?? "", runtime: runtime,
                                            state: entry["state"] as? String ?? "", isAvailable: available),
                    dataBytes: sizes.isEmpty ? nil : sizes.reduce(0, +)))
            }
        }
        return rows.sorted { ($0.device.runtime, $0.device.name, $0.device.id) < ($1.device.runtime, $1.device.name, $1.device.id) }
    }

    /// `simctl runtime list -j`: a dictionary keyed by image identifier. Unusable = simctl's state says so; transient
    /// states (Mounting, Deleting, ...) count as usable so they are never offered for deletion.
    public static func simctlRuntimes(_ data: Data) throws(GlintError) -> [RuntimeRow] {
        guard let root = jsonObject(data) as? [String: Any] else { throw unparseable("simctl runtime list -j") }
        var rows: [RuntimeRow] = []
        for (key, value) in root {
            guard let entry = value as? [String: Any] else { continue }
            let identifier = entry["identifier"] as? String ?? key
            guard !identifier.isEmpty else { continue }
            let rawState = entry["state"] as? String ?? ""
            let unusable = rawState.lowercased().contains("unusable")
            let platform = platformName(platformIdentifier: entry["platformIdentifier"] as? String,
                                        runtimeIdentifier: entry["runtimeIdentifier"] as? String)
            var name = [platform, entry["version"] as? String].compactMap { $0 }.joined(separator: " ")
            if let build = entry["build"] as? String, !build.isEmpty { name += " (\(build))" }
            rows.append(RuntimeRow(
                device: SimulatorDevice(id: identifier, name: name.isEmpty ? identifier : name, runtime: identifier,
                                        state: unusable ? RuntimeState.unusable : RuntimeState.usable,
                                        isAvailable: !unusable),
                rawState: rawState,
                deletable: entry["deletable"] as? Bool ?? true,
                sizeBytes: (entry["sizeBytes"] as? NSNumber)?.int64Value,
                runtimeIdentifier: entry["runtimeIdentifier"] as? String))
        }
        return rows.sorted { ($0.device.name, $0.device.id) < ($1.device.name, $1.device.id) }
    }

    /// `simctl list -j runtimes`: every runtime identifier simctl knows, available or not. A device whose runtime is
    /// in this set (or still has a disk image) is only temporarily unavailable; one in neither is orphaned.
    public static func simctlRuntimeIdentifiers(_ data: Data) throws(GlintError) -> Set<String> {
        guard let root = jsonObject(data) as? [String: Any], let list = root["runtimes"] as? [[String: Any]] else {
            throw unparseable("simctl list -j runtimes")
        }
        return Set(list.compactMap { $0["identifier"] as? String }.filter { !$0.isEmpty })
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-17-2" -> "iOS 17.2".
    public static func runtimeDisplayName(_ runtimeIdentifier: String) -> String {
        guard let range = runtimeIdentifier.range(of: "SimRuntime.") else { return runtimeIdentifier }
        let rest = runtimeIdentifier[range.upperBound...]
        guard let dash = rest.firstIndex(of: "-") else { return String(rest) }
        let version = rest[rest.index(after: dash)...].replacingOccurrences(of: "-", with: ".")
        return "\(rest[..<dash]) \(version)"
    }

    static func platformName(platformIdentifier: String?, runtimeIdentifier: String?) -> String? {
        let known = ["iphonesimulator": "iOS", "appletvsimulator": "tvOS", "watchsimulator": "watchOS",
                     "xrsimulator": "visionOS"]
        if let p = platformIdentifier?.split(separator: ".").last.map({ $0.lowercased() }), let name = known[p] {
            return name
        }
        if let r = runtimeIdentifier, let range = r.range(of: "SimRuntime.") {
            return String(r[range.upperBound...].prefix { $0 != "-" })
        }
        return nil
    }

    // MARK: launchctl

    /// `launchctl print <domain>/<label>`: the top-level `path = ` property (nested blocks such as `arguments = {`
    /// are skipped).
    public static func launchdPlistPath(fromPrint text: String) -> String? {
        var depth = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if depth == 1, trimmed.hasPrefix("path = ") {
                let path = trimmed.dropFirst("path = ".count).trimmingCharacters(in: .whitespaces)
                return path.isEmpty ? nil : path
            }
            if trimmed.hasSuffix("{") {
                depth += 1
            } else if trimmed == "}" {
                depth -= 1
            }
        }
        return nil
    }

    /// `launchctl print <domain>`: the `services = {` block, one "<pid> <status> <label>" line per service (pid 0:
    /// not running; status an exit code, "-" or flags such as "(pe)"). Only that block is read.
    public static func launchdServices(fromPrint text: String) -> [LaunchdServiceEntry] {
        var inBlock = false
        var out: [LaunchdServiceEntry] = []
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !inBlock {
                if trimmed == "services = {" { inBlock = true }
                continue
            }
            if trimmed == "}" { break }
            let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2, let label = parts.last, let pid = Int32(parts[0]) else { continue }
            let status = parts.count >= 3 ? Int32(parts[1]) : nil
            out.append(LaunchdServiceEntry(label: String(label), pid: pid > 0 ? pid : nil, lastExitStatus: status))
        }
        return out
    }

    /// `launchctl print-disabled <domain>`: `"<label>" => enabled|disabled` lines.
    public static func launchdDisabled(fromPrintDisabled text: String) -> (disabled: Set<String>, enabled: Set<String>) {
        var disabled = Set<String>()
        var enabled = Set<String>()
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("\""), let close = trimmed.dropFirst().firstIndex(of: "\"") else { continue }
            let label = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            let rest = trimmed[trimmed.index(after: close)...].trimmingCharacters(in: .whitespaces)
            guard rest.hasPrefix("=>") else { continue }
            let value = rest.dropFirst(2).trimmingCharacters(in: .whitespaces)
            if value == "disabled" { disabled.insert(label) } else if value == "enabled" { enabled.insert(label) }
        }
        return (disabled, enabled)
    }

    // MARK: tmutil

    /// `tmutil listlocalsnapshots /` ("com.apple.TimeMachine.2026-10-22-101530.local" per line; other APFS snapshots
    /// such as com.apple.os.update-* are not Time Machine's and are skipped). Bare date lines
    /// (`listlocalsnapshotdates`) are accepted too.
    public static func localSnapshotDates(_ text: String) -> [String] {
        var dates: [String] = []
        for line in text.split(separator: "\n") {
            var s = line.trimmingCharacters(in: .whitespaces)[...]
            if s.hasPrefix("com.apple.TimeMachine.") { s = s.dropFirst("com.apple.TimeMachine.".count) }
            if s.hasSuffix(".local") { s = s.dropLast(".local".count) }
            if isSnapshotDate(String(s)), !dates.contains(String(s)) { dates.append(String(s)) }
        }
        return dates
    }

    /// "YYYY-MM-DD-HHMMSS".
    public static func isSnapshotDate(_ s: String) -> Bool {
        let chars = Array(s.utf8)
        guard chars.count == 17 else { return false }
        for (i, c) in chars.enumerated() {
            if [4, 7, 10].contains(i) {
                if c != UInt8(ascii: "-") { return false }
            } else if !(UInt8(ascii: "0")...UInt8(ascii: "9")).contains(c) {
                return false
            }
        }
        return true
    }

    // MARK: brew

    /// `brew cleanup --prune=all --dry-run`: the "Would remove" / "Would prune" lines (and any formula listed under
    /// "Would autoremove"), plus the "would free approximately X" total.
    public static func brewCleanupDryRun(_ text: String) -> (items: [String], bytes: ByteCount?) {
        var items: [String] = []
        var bytes: ByteCount?
        var inAutoremove = false
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Would remove: ") {
                inAutoremove = false
                items.append(String(line.dropFirst("Would remove: ".count)))
            } else if line.hasPrefix("Would ") {
                inAutoremove = false
                items.append(line)
            } else if line.hasPrefix("==> Would autoremove") {
                inAutoremove = true
            } else if line.hasPrefix("==>") {
                inAutoremove = false
                if let r = line.range(of: "approximately "), let size = line[r.upperBound...].split(separator: " ").first {
                    bytes = parseSize(String(size))
                }
            } else if line.hasPrefix("Warning:") || line.hasPrefix("Error:") {
                inAutoremove = false
            } else if inAutoremove, !line.isEmpty {
                items.append("autoremove formula \(line)")
            }
        }
        return (items, bytes)
    }

    /// Homebrew's disk_usage_readable: "64B", "35.1KB", "1,234.5MB", "2.1GB" in powers of 1024.
    public static func parseSize(_ s: String) -> ByteCount? {
        let cleaned = s.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: CharacterSet(charactersIn: " .()"))
        let units: [(String, Double)] = [("TB", 4), ("GB", 3), ("MB", 2), ("KB", 1), ("B", 0)]
        for (unit, power) in units where cleaned.uppercased().hasSuffix(unit) {
            guard let value = Double(cleaned.dropLast(unit.count)) else { return nil }
            return ByteCount((value * pow(1024, power)).rounded())
        }
        return nil
    }

    // MARK: docker

    /// `docker system df --format "{{json .}}"`, one JSON object per line. `docker system prune -f` leaves volumes
    /// alone, so the volume row is not listed.
    public static func dockerDiskUsage(_ text: String) -> [String] {
        var rows: [String] = []
        for line in text.split(separator: "\n") {
            guard let object = jsonObject(Data(line.utf8)) as? [String: Any], let type = object["Type"] as? String else {
                continue
            }
            if type.lowercased().contains("volume") { continue }
            let reclaimable = object["Reclaimable"] as? String ?? "?"
            rows.append("\(type): \(reclaimable) reclaimable")
        }
        return rows
    }

    // MARK: stderr

    /// The last `maxBytes` bytes as text, cut on a UTF-8 boundary.
    public static func tail(_ data: Data, maxBytes: Int = ToolRunner.stderrTailLimit) -> String {
        guard maxBytes > 0 else { return "" }
        var slice = data.suffix(maxBytes)
        while let first = slice.first, first & 0xC0 == 0x80 { slice = slice.dropFirst() }
        return String(decoding: slice, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// ToolRunner's own notes first, then as much of the tool's stderr tail as still fits in `maxBytes`.
    public static func composeTail(notes: [String], stderr: Data, maxBytes: Int = ToolRunner.stderrTailLimit) -> String {
        let noteText = notes.filter { !$0.isEmpty }.joined(separator: "\n")
        let noteBytes = noteText.utf8.count
        if noteBytes >= maxBytes { return tail(Data(noteText.utf8), maxBytes: maxBytes) }
        let room = maxBytes - noteBytes - (noteText.isEmpty ? 0 : 1)
        let err = tail(stderr, maxBytes: room)
        return [noteText, err].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // MARK: Helpers

    /// JSON from the first "{" on (a tool may print a banner line before it).
    static func jsonObject(_ data: Data) -> Any? {
        guard let start = data.firstIndex(of: UInt8(ascii: "{")) else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(data[start...]))
    }

    static func unparseable(_ command: String) -> GlintError {
        .toolFailed(command: command, status: ToolRunner.Status.unparseableOutput, stderr: "output could not be parsed")
    }
}
