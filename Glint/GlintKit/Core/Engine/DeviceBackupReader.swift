// GlintCore engine · DeviceBackupReader: what a Finder / iTunes device backup's Info.plist says about it (device name,
// product type, last backup date, the device it belongs to). Read through the backup folder's descriptor, never
// following a symlink and never reading a dataless file. A missing plist leaves a plain row; one that is there but
// cannot be read (truncated, oversized, a symlink, not downloaded) says so on the row.
import Darwin
import Foundation

public enum DeviceBackupReader {
    /// Backup Info.plists carry the device's app list; anything above this is not one we read.
    static let maxInfoPlistBytes = 16 << 20
    static let infoPlistName = "Info.plist"

    /// What one backup folder's Info.plist gave.
    public enum Reading: Sendable, Equatable {
        /// The device facts.
        case info(DeviceBackupInfo)
        /// No Info.plist, or one that names no device: a plain row.
        case noInfo
        /// An Info.plist is there but could not be read or parsed.
        case unreadable
    }

    /// The metadata of the backup folder `name` directly beneath `root`, or nil.
    public static func info(backup name: String, beneath root: AllowedRoot) -> DeviceBackupInfo? {
        if case .info(let info) = read(backup: name, beneath: root) { return info }
        return nil
    }

    /// Reads the backup folder `name` directly beneath `root`, telling a missing plist from an unreadable one.
    public static func read(backup name: String, beneath root: AllowedRoot) -> Reading {
        guard case .opened(let rootDir, _) = Posix.openComponents(root.canonicalPath),
              case .success(let backup) = rootDir.openChild(name, beneath: true) else { return .noInfo }
        if case .failure(let error) = backup.lstat(infoPlistName), error.code == ENOENT { return .noInfo }
        guard let data = backup.readRegularFile(infoPlistName, maxBytes: maxInfoPlistBytes),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            Log.scan.info("device backup \(name, privacy: .private): Info.plist could not be read")
            return .unreadable
        }
        return info(from: plist).map(Reading.info) ?? .noInfo
    }

    /// Parses the keys Glint uses. nil when the plist names neither the device nor its identifier.
    public static func info(from plist: [String: Any]) -> DeviceBackupInfo? {
        let name = nonEmpty(plist["Device Name"]) ?? nonEmpty(plist["Display Name"])
        let product = nonEmpty(plist["Product Type"])
        let identifier = nonEmpty(plist["Unique Identifier"]) ?? nonEmpty(plist["Target Identifier"])
        let key: String
        if let identifier {
            key = identifier.uppercased()
        } else if name != nil || product != nil {
            key = (name ?? "") + "|" + (product ?? "")
        } else {
            return nil
        }
        return DeviceBackupInfo(deviceName: name, productType: product, lastBackupDate: plist["Last Backup Date"] as? Date,
                                deviceKey: key)
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let s = value as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
