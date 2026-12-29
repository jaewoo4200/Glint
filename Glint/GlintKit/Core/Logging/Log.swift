// GlintCore · Log: one os.Logger per category. Persisted levels on macOS: notice/default, error, fault
// (info only around faults, debug never), so after-the-fact records use .notice and failures .error/.fault.
import os

public enum Log {
    public static let subsystem = "com.jaewoolee.Glint"

    public static let app = Logger(subsystem: subsystem, category: "app")
    public static let scan = Logger(subsystem: subsystem, category: "scan")
    public static let dispose = Logger(subsystem: subsystem, category: "dispose")
    public static let safety = Logger(subsystem: subsystem, category: "safety")
    public static let permissions = Logger(subsystem: subsystem, category: "permissions")
    public static let store = Logger(subsystem: subsystem, category: "store")
    public static let ui = Logger(subsystem: subsystem, category: "ui")
}
