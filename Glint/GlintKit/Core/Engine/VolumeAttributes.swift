// GlintCore engine · VolumeAttributes: ATTR_VOL_UUID and case sensitivity of the volume behind an open fd.
import Darwin
import Foundation

public struct VolumeAttributes: Sendable, Hashable {
    public var uuid: String?
    public var isCaseSensitive: Bool

    /// fgetattrlist with ATTR_VOL_INFO | ATTR_VOL_CAPABILITIES | ATTR_VOL_UUID. Returned in bit order:
    /// capabilities (0x20000, 32 bytes) then uuid (0x40000, 16 bytes).
    public static func read(_ dir: borrowing DirHandle) -> VolumeAttributes? {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.volattr = attrgroup_t(UInt32(ATTR_VOL_INFO) | 0x20000 | 0x40000)
        let size = 4 + MemoryLayout<attribute_set_t>.size + MemoryLayout<vol_capabilities_attr_t>.size + 16 + 64
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { buffer.deallocate() }
        guard fgetattrlist(dir.fd, &list, buffer, size, UInt32(FSOPT_NOFOLLOW)) == 0 else { return nil }
        var p = UnsafeRawPointer(buffer) + 4
        // Without ATTR_CMN_RETURNED_ATTRS the buffer holds only the requested volume attributes.
        var result = VolumeAttributes(uuid: nil, isCaseSensitive: false)
        let caps = p.loadUnaligned(as: vol_capabilities_attr_t.self)
        p += MemoryLayout<vol_capabilities_attr_t>.size
        let format = Int(VOL_CAPABILITIES_FORMAT)
        let valid = withUnsafeBytes(of: caps.valid) { $0.load(fromByteOffset: format * 4, as: UInt32.self) }
        let capabilities = withUnsafeBytes(of: caps.capabilities) { $0.load(fromByteOffset: format * 4, as: UInt32.self) }
        if valid & UInt32(VOL_CAP_FMT_CASE_SENSITIVE) != 0 {
            result.isCaseSensitive = capabilities & UInt32(VOL_CAP_FMT_CASE_SENSITIVE) != 0
        }
        var raw = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        withUnsafeMutableBytes(of: &raw) { $0.copyMemory(from: UnsafeRawBufferPointer(start: p, count: 16)) }
        let uuid = UUID(uuid: raw)
        if uuid.uuidString != "00000000-0000-0000-0000-000000000000" { result.uuid = uuid.uuidString }
        return result
    }
}
