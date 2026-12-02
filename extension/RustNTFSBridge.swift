import Foundation
import FSKit

/// 与 C ABI 交互的 Swift 强类型封装与错误映射层
enum RustNTFSBridge {
    static func lastPOSIXError(fallback: POSIXErrorCode = .EIO) -> NSError {
        let rawCode = thlntfs_last_errno()
        let code = rawCode != 0 ? Int(rawCode) : Int(fallback.rawValue)
        let msg = thlntfs_last_error().map { String(cString: $0) } ?? ""
        let userInfo: [String: Any] = msg.isEmpty ? [:] : [NSLocalizedDescriptionKey: msg]
        return NSError(domain: NSPOSIXErrorDomain, code: code, userInfo: userInfo)
    }

    static func uuid(fromSerial serial: UInt64) -> UUID {
        var bytes: uuid_t = (
            0x54, 0x48, 0x4C, 0x4E, // "THLN" 固定命名空间前缀
            0x54, 0x46, 0x40, 0x00,
            UInt8((serial >> 56) & 0xFF),
            UInt8((serial >> 48) & 0xFF),
            UInt8((serial >> 40) & 0xFF),
            UInt8((serial >> 32) & 0xFF),
            UInt8((serial >> 24) & 0xFF),
            UInt8((serial >> 16) & 0xFF),
            UInt8((serial >> 8) & 0xFF),
            UInt8(serial & 0xFF)
        )
        bytes.6 = (bytes.6 & 0x0F) | 0x40 // RFC 4122 version bits
        bytes.8 = (bytes.8 & 0x3F) | 0x80 // RFC 4122 variant bits
        return UUID(uuid: bytes)
    }

    static func probe(device: BlockDeviceIO) throws -> thlntfs_probe_info_t {
        var cfg = device.makeConfig(allowWrite: false)
        var info = thlntfs_probe_info_t()
        let rc = withExtendedLifetime(device) {
            thlntfs_probe(&cfg, &info)
        }
        guard rc == 0 else {
            throw NSError(
                domain: FSKitErrorDomain,
                code: FSError.Code.resourceUnrecognized.rawValue,
                userInfo: [NSLocalizedDescriptionKey: lastPOSIXError().localizedDescription]
            )
        }
        return info
    }

    static func extractCString<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else { return "" }
            return String(cString: ptr)
        }
    }

    static func populateAttributes(_ raw: thlntfs_attr_t, into target: FSItem.Attributes, wanted: FSItem.GetAttributesRequest? = nil) {
        let want = wanted?.wantedAttributes
        func shouldSet(_ attr: FSItem.Attribute) -> Bool {
            want?.contains(attr) ?? true
        }

        if shouldSet(.type) {
            switch raw.file_type {
            case UInt8(THLNTFS_FT_DIR.rawValue): target.type = .directory
            case UInt8(THLNTFS_FT_SYMLINK.rawValue): target.type = .symlink
            case UInt8(THLNTFS_FT_FILE.rawValue): target.type = .file
            default: target.type = .unknown
            }
        }
        if shouldSet(.mode) { target.mode = UInt32(raw.mode) }
        if shouldSet(.linkCount) { target.linkCount = UInt32(raw.link_count) }
        if shouldSet(.uid) { target.uid = 99 } // _unknown / ignore ownership
        if shouldSet(.gid) { target.gid = 99 }
        if shouldSet(.flags) { target.flags = raw.file_attributes }
        if shouldSet(.size) { target.size = raw.size }
        if shouldSet(.allocSize) { target.allocSize = raw.alloc_size }
        if shouldSet(.fileID) {
            let mappedID: UInt64 = raw.record_number == THLNTFS_ROOT_RECORD
                ? FSItem.Identifier.rootDirectory.rawValue
                : raw.record_number
            target.fileID = FSItem.Identifier(rawValue: mappedID) ?? .invalid
        }
        if shouldSet(.accessTime) {
            target.accessTime = timespec(tv_sec: Int(raw.atime_sec), tv_nsec: Int(raw.atime_nsec))
        }
        if shouldSet(.modifyTime) {
            target.modifyTime = timespec(tv_sec: Int(raw.mtime_sec), tv_nsec: Int(raw.mtime_nsec))
        }
        if shouldSet(.changeTime) {
            target.changeTime = timespec(tv_sec: Int(raw.ctime_sec), tv_nsec: Int(raw.ctime_nsec))
        }
        if shouldSet(.birthTime) {
            target.birthTime = timespec(tv_sec: Int(raw.crtime_sec), tv_nsec: Int(raw.crtime_nsec))
        }
    }
}
