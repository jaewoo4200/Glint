import Darwin
import os

/// Process-wide I/O policies set once at launch, before any scan (scans must not download iCloud items, mount autofs triggers or rewrite atimes).
/// All three constants exist in the macOS 27.0 SDK (`sys/resource.h`); the process default for each is ON.
public enum IOPolicy {
    public struct Setting: Sendable, Hashable, CustomStringConvertible {
        public let name: String
        public let type: Int32
        public let value: Int32
        /// The bits of a read-back value that carry the policy. The materialize policy can come back with extra
        /// flags (`IOPOL_MATERIALIZE_DATALESS_FILES_ORIG`, 4), so only `…_BASIC_MASK` (3) is compared.
        public let mask: Int32

        public init(name: String, type: Int32, value: Int32, mask: Int32 = ~0) {
            self.name = name
            self.type = type
            self.value = value
            self.mask = mask
        }

        /// True when a value read back with `getiopolicy_np` is this setting.
        public func matches(_ readBack: Int32?) -> Bool {
            guard let readBack else { return false }
            return readBack & mask == value & mask
        }

        public var description: String { "\(name)=\(value)" }
    }

    public struct Failure: Error, Sendable, Hashable {
        public enum Kind: Sendable, Hashable {
            /// `setiopolicy_np` returned -1 (`posixCode` is errno).
            case rejected(posixCode: Int32)
            /// The call succeeded but `getiopolicy_np` reads back something else (nil: the read failed).
            case didNotStick(readBack: Int32?)
        }

        public let setting: Setting
        public let kind: Kind
    }

    public static let processDefaults: [Setting] = [
        // Listing or stat-ing an iCloud dataless item must not download it (EDEADLK instead).
        Setting(name: "materializeDatalessFiles", type: IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES,
                value: IOPOL_MATERIALIZE_DATALESS_FILES_OFF, mask: IOPOL_MATERIALIZE_DATALESS_FILES_BASIC_MASK),
        // Walking into an autofs trigger (e.g. /System/Volumes/Data/home) must not mount it.
        Setting(name: "triggerResolve", type: IOPOL_TYPE_VFS_TRIGGER_RESOLVE, value: IOPOL_VFS_TRIGGER_RESOLVE_OFF),
        // Reading directories and files during scans must not rewrite access times.
        Setting(name: "atimeUpdates", type: IOPOL_TYPE_VFS_ATIME_UPDATES, value: IOPOL_ATIME_UPDATES_OFF),
    ]

    /// Applies `processDefaults` at IOPOL_SCOPE_PROCESS and reads each one back. Logs one .notice when all three
    /// stick and an .error per failure in every build (a policy that is accepted but does not stick is a failure
    /// too, not only a debug assert).
    @discardableResult
    public static func applyProcessDefaults() -> [Failure] {
        var failures: [Failure] = []
        for setting in processDefaults {
            if setiopolicy_np(setting.type, IOPOL_SCOPE_PROCESS, setting.value) != 0 {
                let failure = Failure(setting: setting, kind: .rejected(posixCode: errno))
                failures.append(failure)
                Log.app.error("setiopolicy_np \(setting.name, privacy: .private) failed: \(String(describing: failure.kind), privacy: .private)")
                continue
            }
            let readBack = current(setting.type)
            if !setting.matches(readBack) {
                failures.append(Failure(setting: setting, kind: .didNotStick(readBack: readBack)))
                Log.app.error("iopolicy \(setting.name, privacy: .private) did not stick: read back \(readBack.map(String.init) ?? "nil", privacy: .private)")
            }
        }
        if failures.isEmpty {
            Log.app.notice("io policies: \(processDefaults.map(\.description).joined(separator: ", "), privacy: .private)")
        }
        return failures
    }

    /// `getiopolicy_np` at process scope; nil when the call fails.
    public static func current(_ type: Int32) -> Int32? {
        let value = getiopolicy_np(type, IOPOL_SCOPE_PROCESS)
        return value < 0 ? nil : value
    }
}
