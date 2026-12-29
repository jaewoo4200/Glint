import Foundation
@testable import GlintCore
import Testing

/// Mach-O headers written byte by byte, so the reader is checked on thin arm64, thin x86_64 and fat files without any
/// real executable (nothing is ever run or changed).
enum MachOFixture {
    static let arm64: UInt32 = 0x0100_000C
    static let x86_64: UInt32 = 0x0100_0007
    static let i386: UInt32 = 0x0000_0007
    static let powerPC: UInt32 = 0x0000_0012
    private static let thinMagic64: UInt32 = 0xFEED_FACF
    private static let fatMagic: UInt32 = 0xCAFE_BABE
    private static let fatMagic64: UInt32 = 0xCAFE_BABF
    private static let padding = 4096

    private static func littleEndian(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.littleEndian) { Array($0) } }
    private static func bigEndian(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.bigEndian) { Array($0) } }
    private static func bigEndian64(_ v: UInt64) -> [UInt8] { withUnsafeBytes(of: v.bigEndian) { Array($0) } }
    private static func padded(_ bytes: [UInt8]) -> Data { Data(bytes + [UInt8](repeating: 0, count: padding)) }

    /// mach_header_64: magic and cputype little-endian as on disk.
    static func thin(_ cpu: UInt32) -> Data { padded(littleEndian(thinMagic64) + littleEndian(cpu) + littleEndian(0)) }

    /// fat_header + fat_arch entries, big-endian.
    static func fat(_ cpus: [UInt32]) -> Data {
        var bytes = bigEndian(fatMagic) + bigEndian(UInt32(cpus.count))
        for cpu in cpus { bytes += bigEndian(cpu) + bigEndian(0) + bigEndian(0x4000) + bigEndian(0x1000) + bigEndian(14) }
        return padded(bytes)
    }

    /// fat_header + fat_arch_64 entries, big-endian.
    static func fat64(_ cpus: [UInt32]) -> Data {
        var bytes = bigEndian(fatMagic64) + bigEndian(UInt32(cpus.count))
        for cpu in cpus {
            bytes += bigEndian(cpu) + bigEndian(0) + bigEndian64(0x4000) + bigEndian64(0x1000) + bigEndian(14) + bigEndian(0)
        }
        return padded(bytes)
    }
}

@Suite struct AppArchitectureTests {
    private func write(_ data: Data, to fx: Fixture, _ relative: String) throws -> URL {
        let url = try fx.file(relative, bytes: 0)
        try data.write(to: url)
        return url
    }

    @Test func aThinArm64ExecutableIsAppleSiliconOnly() throws {
        let fx = try Fixture()
        let url = try write(MachOFixture.thin(MachOFixture.arm64), to: fx, "arm")

        #expect(MachOArchitectureReader.architecture(ofExecutable: url) == .appleSilicon)
    }

    @Test func aThinX86ExecutableIsIntelOnly() throws {
        let fx = try Fixture()
        let url = try write(MachOFixture.thin(MachOFixture.x86_64), to: fx, "intel")

        #expect(MachOArchitectureReader.architecture(ofExecutable: url) == .intel)
    }

    @Test func aFatExecutableWithBothIsUniversal() throws {
        let fx = try Fixture()
        let fat = try write(MachOFixture.fat([MachOFixture.x86_64, MachOFixture.arm64]), to: fx, "fat")
        let fat64 = try write(MachOFixture.fat64([MachOFixture.arm64, MachOFixture.x86_64]), to: fx, "fat64")

        #expect(MachOArchitectureReader.architecture(ofExecutable: fat) == .universal)
        #expect(MachOArchitectureReader.architecture(ofExecutable: fat64) == .universal)
    }

    @Test func aFatExecutableWithOnlyIntelSlicesIsIntelOnly() throws {
        let fx = try Fixture()
        let url = try write(MachOFixture.fat([MachOFixture.i386, MachOFixture.x86_64]), to: fx, "old")

        #expect(MachOArchitectureReader.architecture(ofExecutable: url) == .intel)
    }

    @Test func anythingElseIsUnknown() throws {
        let fx = try Fixture()
        let script = try fx.file("script", bytes: 64, fill: 0x23)
        let empty = try fx.file("empty", bytes: 0)
        let ppc = try write(MachOFixture.thin(MachOFixture.powerPC), to: fx, "ppc")
        let truncated = try write(MachOFixture.fat([MachOFixture.arm64]).prefix(12), to: fx, "cut")
        try fx.symlink("link", to: "arm")
        _ = try write(MachOFixture.thin(MachOFixture.arm64), to: fx, "arm")

        #expect(MachOArchitectureReader.architecture(ofExecutable: script) == .unknown)
        #expect(MachOArchitectureReader.architecture(ofExecutable: empty) == .unknown)
        #expect(MachOArchitectureReader.architecture(ofExecutable: ppc) == .unknown)
        #expect(MachOArchitectureReader.architecture(ofExecutable: truncated) == .unknown)
        #expect(MachOArchitectureReader.architecture(ofExecutable: fx.root.appending(path: "link")) == .unknown)
        #expect(MachOArchitectureReader.architecture(ofExecutable: fx.root.appending(path: "missing")) == .unknown)
    }

    @Test func theBundleArchitectureComesFromItsMainExecutableAndLeavesTheFileAsItWas() throws {
        let fx = try Fixture()
        let bundle = try fx.dir("Apps/Fat.app")
        let executable = try write(MachOFixture.fat([MachOFixture.arm64, MachOFixture.x86_64]), to: fx,
                                   "Apps/Fat.app/Contents/MacOS/Fat")
        let before = try Data(contentsOf: executable)

        let found = MachOArchitectureReader.architecture(ofBundle: bundle, executableName: "Fat")
        let missingName = MachOArchitectureReader.architecture(ofBundle: bundle, executableName: nil)

        #expect(found == .universal)
        #expect(missingName == .unknown)
        #expect(try Data(contentsOf: executable) == before)
    }

    @Test func theCatalogEnrichmentFillsTheArchitecture() async throws {
        let fx = try Fixture()
        let info: [String: Any] = ["CFBundleIdentifier": "com.example.arm", "CFBundleExecutable": "Main"]
        try fx.dir("Applications/Arm.app/Contents/MacOS")
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: fx.root.appending(path: "Applications/Arm.app/Contents/Info.plist"))
        _ = try write(MachOFixture.thin(MachOFixture.arm64), to: fx, "Applications/Arm.app/Contents/MacOS/Main")
        let service = AppCatalogService(environment: fx.environment(),
                                        folders: [.init(url: fx.root.appending(path: "Applications"), depth: 1)])

        let listed = try #require(service.list().first)
        let enriched = AppCatalogService.enriched(listed)

        #expect(listed.architecture == nil)
        #expect(enriched.architecture == .appleSilicon)
    }
}
