// GlintCore engine · MachOArchitectureReader: which CPUs an app's main executable runs on (앱 정보, read only).
//
// Reads only the first bytes of the file (the thin mach_header or the fat header and its arch table), opened
// read-only without following a symlink. Nothing is executed, mapped or written; `Bundle` is not used, so no
// bundle is loaded or cached for the read.
import Darwin
import Foundation

public enum MachOArchitectureReader {
    private static let thinMagic32: UInt32 = 0xFEED_FACE
    private static let thinMagic64: UInt32 = 0xFEED_FACF
    private static let fatMagic32: UInt32 = 0xCAFE_BABE
    private static let fatMagic64: UInt32 = 0xCAFE_BABF
    private static let cpuARM64: UInt32 = 0x0100_000C
    private static let cpuX86_64: UInt32 = 0x0100_0007
    private static let cpuI386: UInt32 = 0x0000_0007

    /// fat_arch is 20 bytes, fat_arch_64 32; the cputype leads both.
    private static let fatArchSize32 = 20
    private static let fatArchSize64 = 32
    private static let headerPrefix = 8
    /// A real universal binary carries a handful of slices; more than this is not a fat Mach-O (the same magic also
    /// starts Java class files).
    private static let maxFatArchs = 16

    /// The architecture of `<bundle>/Contents/MacOS/<executableName>`; `.unknown` without a name.
    public static func architecture(ofBundle bundle: URL, executableName: String?) -> AppArchitecture {
        guard let name = executableName, !name.isEmpty, !name.contains("/") else { return .unknown }
        return architecture(ofExecutable: bundle.appending(path: "Contents/MacOS").appending(path: name))
    }

    public static func architecture(ofExecutable url: URL) -> AppArchitecture {
        guard let header = readPrefix(url, count: headerPrefix + maxFatArchs * fatArchSize64) else { return .unknown }
        return classify(cpuTypes(in: header))
    }

    // MARK: Parsing

    static func cpuTypes(in header: [UInt8]) -> [UInt32] {
        guard header.count >= headerPrefix else { return [] }
        let magicBE = bigEndian(header, at: 0)
        if magicBE == fatMagic32 || magicBE == fatMagic64 {
            return fatCPUTypes(header, entrySize: magicBE == fatMagic64 ? fatArchSize64 : fatArchSize32)
        }
        let magicLE = littleEndian(header, at: 0)
        if magicLE == thinMagic64 || magicLE == thinMagic32 { return [littleEndian(header, at: 4)] }
        return []
    }

    private static func fatCPUTypes(_ header: [UInt8], entrySize: Int) -> [UInt32] {
        let count = Int(bigEndian(header, at: 4))
        guard count > 0, count <= maxFatArchs, header.count >= headerPrefix + count * entrySize else { return [] }
        return (0..<count).map { bigEndian(header, at: headerPrefix + $0 * entrySize) }
    }

    static func classify(_ cpus: [UInt32]) -> AppArchitecture {
        let arm = cpus.contains(cpuARM64)
        let intel = cpus.contains(cpuX86_64) || cpus.contains(cpuI386)
        switch (arm, intel) {
        case (true, true): return .universal
        case (true, false): return .appleSilicon
        case (false, true): return .intel
        case (false, false): return .unknown
        }
    }

    private static func bigEndian(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        bytes[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func littleEndian(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        bytes[offset..<offset + 4].reversed().reduce(0) { $0 << 8 | UInt32($1) }
    }

    // MARK: Reading

    /// Up to `count` bytes from the start of a regular file; nil for a symlink, a folder, a dataless file or a file that
    /// cannot be read.
    private static func readPrefix(_ url: URL, count: Int) -> [UInt8]? {
        let path = url.path(percentEncoded: false)
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            let code = errno
            if code != ENOENT, code != ELOOP {
                Log.scan.debug("architecture: cannot open an executable (errno \(code, privacy: .private))")
            }
            return nil
        }
        defer { close(fd) }
        var st = stat()
        // A dataless (iCloud-only) file is never read: reading it would download it.
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_flags & UInt32(SF_DATALESS) == 0 else {
            return nil
        }
        var buffer = [UInt8](repeating: 0, count: count)
        let read = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, count, 0) }
        guard read > 0 else { return nil }
        return Array(buffer.prefix(read))
    }
}
