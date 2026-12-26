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
        if shouldSet(.flags) {
            // 仅将 Windows HIDDEN (0x02) 映射为 macOS UF_HIDDEN (0x8000)；
            // 严禁把 FILE_ATTRIBUTE_HIDDEN/SYSTEM (0x02/0x04) 直接传入 BSD st_flags，否则会变成 UF_IMMUTABLE/UF_APPEND 锁死写入。
            var bsdFlags: UInt32 = 0
            if (raw.file_attributes & 0x0002) != 0 {
                bsdFlags |= UInt32(UF_HIDDEN)
            }
            target.flags = bsdFlags
        }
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

    /// 统一处理创建与修改属性时的 `SetAttributesRequest`（含按 MFT 记录号执行大小截断、时间戳与已消费属性标记）
    static func applyAttributes(_ request: FSItem.SetAttributesRequest, toRecord recordNumber: UInt64, fallbackPath: String, onVolume vol: OpaquePointer) throws {
        if request.isValid(.size) {
            let rc = fallbackPath.withCString { cPath in
                thlntfs_truncate_record(vol, recordNumber, cPath, request.size)
            }
            guard rc >= 0 else { throw lastPOSIXError() }
            request.consumedAttributes.insert(.size)
        }

        let hasAccess = request.isValid(.accessTime)
        let hasModify = request.isValid(.modifyTime)
        let hasChange = request.isValid(.changeTime)
        let hasBirth = request.isValid(.birthTime)
        if hasAccess || hasModify || hasChange || hasBirth {
            var aSec = hasAccess ? Int64(request.accessTime.tv_sec) : 0
            var mSec = hasModify ? Int64(request.modifyTime.tv_sec) : 0
            var cSec = hasChange ? Int64(request.changeTime.tv_sec) : 0
            var crSec = hasBirth ? Int64(request.birthTime.tv_sec) : 0
            let rc = fallbackPath.withCString { cPath in
                withUnsafePointer(to: &aSec) { ap in
                    withUnsafePointer(to: &mSec) { mp in
                        withUnsafePointer(to: &cSec) { cp in
                            withUnsafePointer(to: &crSec) { crp in
                                thlntfs_set_times_record(
                                    vol,
                                    recordNumber,
                                    cPath,
                                    hasAccess ? ap : nil,
                                    hasModify ? mp : nil,
                                    hasChange ? cp : nil,
                                    hasBirth ? crp : nil
                                )
                            }
                        }
                    }
                }
            }
            guard rc == 0 else { throw lastPOSIXError() }
            if hasAccess { request.consumedAttributes.insert(.accessTime) }
            if hasModify { request.consumedAttributes.insert(.modifyTime) }
            if hasChange { request.consumedAttributes.insert(.changeTime) }
            if hasBirth { request.consumedAttributes.insert(.birthTime) }
        }

        // NTFS 忽略 POSIX 所有权与权限位；安全消费这些字段防止 Finder/VFS 拷贝报 EPERM/EINVAL
        for ignorable in [FSItem.Attribute.uid, .gid, .mode, .flags, .allocSize] where request.isValid(ignorable) {
            request.consumedAttributes.insert(ignorable)
        }
    }

    static func applyAttributes(_ request: FSItem.SetAttributesRequest, toPath path: String, onVolume vol: OpaquePointer) throws {
        if request.isValid(.size) {
            let rc = path.withCString { cPath in
                thlntfs_truncate_path(vol, cPath, request.size)
            }
            guard rc >= 0 else { throw lastPOSIXError() }
            request.consumedAttributes.insert(.size)
        }

        let hasAccess = request.isValid(.accessTime)
        let hasModify = request.isValid(.modifyTime)
        let hasChange = request.isValid(.changeTime)
        let hasBirth = request.isValid(.birthTime)
        if hasAccess || hasModify || hasChange || hasBirth {
            var aSec = hasAccess ? Int64(request.accessTime.tv_sec) : 0
            var mSec = hasModify ? Int64(request.modifyTime.tv_sec) : 0
            var cSec = hasChange ? Int64(request.changeTime.tv_sec) : 0
            var crSec = hasBirth ? Int64(request.birthTime.tv_sec) : 0
            let rc = path.withCString { cPath in
                withUnsafePointer(to: &aSec) { ap in
                    withUnsafePointer(to: &mSec) { mp in
                        withUnsafePointer(to: &cSec) { cp in
                            withUnsafePointer(to: &crSec) { crp in
                                thlntfs_set_times_path(
                                    vol,
                                    cPath,
                                    hasAccess ? ap : nil,
                                    hasModify ? mp : nil,
                                    hasChange ? cp : nil,
                                    hasBirth ? crp : nil
                                )
                            }
                        }
                    }
                }
            }
            guard rc == 0 else { throw lastPOSIXError() }
            if hasAccess { request.consumedAttributes.insert(.accessTime) }
            if hasModify { request.consumedAttributes.insert(.modifyTime) }
            if hasChange { request.consumedAttributes.insert(.changeTime) }
            if hasBirth { request.consumedAttributes.insert(.birthTime) }
        }

        // NTFS 忽略 POSIX 所有权与权限位；安全消费这些字段防止 Finder/VFS 拷贝报 EPERM/EINVAL
        for ignorable in [FSItem.Attribute.uid, .gid, .mode, .flags, .allocSize] where request.isValid(ignorable) {
            request.consumedAttributes.insert(ignorable)
        }
    }
}
