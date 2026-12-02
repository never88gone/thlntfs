import Foundation
import FSKit

/// FSKit 卷操作核心实现（全面支持挂载、卸载、目录枚举、属性读写、内容读写与增删改）
final class NTFSVolume: FSVolume, FSVolume.Operations, FSVolume.ReadWriteOperations, FSVolume.PathConfOperations {
    private let device: BlockDeviceIO
    private var handle: OpaquePointer?
    private let stateLock = NSLock()
    private let isReadOnlyRequested: Bool
    private var cachedClusterSize: Int = 4096

    init(volumeID: FSVolume.Identifier, volumeName: FSFileName, device: BlockDeviceIO, readOnly: Bool) {
        self.device = device
        self.isReadOnlyRequested = readOnly || !device.isWritable
        super.init(volumeID: volumeID, volumeName: volumeName)
    }

    deinit {
        closeHandle()
    }

    private func closeHandle() {
        stateLock.lock()
        let h = handle
        handle = nil
        stateLock.unlock()
        if let h {
            thlntfs_volume_unmount(h)
        }
    }

    private func requireHandle() throws -> OpaquePointer {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let h = handle else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENXIO))
        }
        return h
    }

    // MARK: - FSVolume.CommonOperations & PathConfOperations

    var supportedVolumeCapabilities: FSVolume.SupportedCapabilities {
        let caps = FSVolume.SupportedCapabilities()
        caps.supportsPersistentObjectIDs = true
        caps.supportsSymbolicLinks = true
        caps.supportsHardLinks = false
        caps.supportsJournal = false
        caps.supportsActiveJournal = false
        caps.supportsSparseFiles = true
        caps.supportsZeroRuns = true
        caps.supportsFastStatFS = true
        caps.supports2TBFiles = true
        caps.supportsHiddenFiles = true
        caps.supports64BitObjectIDs = true
        caps.doesNotSupportSettingFilePermissions = true
        caps.caseFormat = .insensitiveCasePreserving
        return caps
    }

    var volumeStatistics: FSStatFSResult {
        let res = FSStatFSResult(fileSystemTypeName: "thlntfs")
        guard let vol = try? requireHandle() else { return res }
        var stats = thlntfs_volume_stats_t()
        if thlntfs_volume_stats(vol, &stats) == 0 {
            let bsize = Int(max(512, stats.cluster_size))
            res.blockSize = bsize
            res.ioSize = 65536
            res.totalBlocks = stats.total_clusters
            res.availableBlocks = stats.free_clusters
            res.freeBlocks = stats.free_clusters
            res.usedBlocks = stats.total_clusters >= stats.free_clusters ? stats.total_clusters - stats.free_clusters : 0
            res.totalBytes = stats.total_size
            res.freeBytes = stats.free_clusters &* UInt64(bsize)
            res.availableBytes = res.freeBytes
            res.usedBytes = res.totalBytes >= res.freeBytes ? res.totalBytes - res.freeBytes : 0
            res.totalFiles = stats.total_files
            res.freeFiles = stats.free_files
        }
        return res
    }

    var maximumLinkCount: Int { 1024 }
    var maximumNameLength: Int { 255 }
    var restrictsOwnershipChanges: Bool { true }
    var truncatesLongNames: Bool { false }
    var maximumFileSizeInBits: Int { 48 }

    func mount(options: FSTaskOptions, replyHandler: @escaping ((any Error)?) -> Void) {
        replyHandler(nil)
    }

    func unmount(replyHandler: @escaping () -> Void) {
        if let vol = try? requireHandle() {
            _ = thlntfs_volume_sync(vol)
        }
        closeHandle()
        replyHandler()
    }

    func synchronize(flags: FSSyncFlags, replyHandler: @escaping ((any Error)?) -> Void) {
        do {
            let vol = try requireHandle()
            guard thlntfs_volume_sync(vol) == 0 else {
                replyHandler(RustNTFSBridge.lastPOSIXError())
                return
            }
            replyHandler(nil)
        } catch {
            replyHandler(error)
        }
    }

    func reclaimItem(_ item: FSItem, replyHandler: @escaping ((any Error)?) -> Void) {
        replyHandler(nil)
    }

    // MARK: - FSVolume.Operations

    func activate(options: FSTaskOptions, replyHandler: @escaping (FSItem?, (any Error)?) -> Void) {
        let forceRO = isReadOnlyRequested || options.taskOptions.contains("--rdonly") || options.taskOptions.contains("-r")
        var cfg = device.makeConfig(allowWrite: !forceRO)
        var volPtr = thlntfs_volume_mount(&cfg, forceRO, false)
        // 若因 Windows 脏标志拒绝 RW 挂载，自动安全回退只读模式保证数据零风险可读
        if volPtr == nil && !forceRO {
            var roCfg = device.makeConfig(allowWrite: false)
            volPtr = thlntfs_volume_mount(&roCfg, true, false)
        }
        guard let mounted = volPtr else {
            replyHandler(nil, RustNTFSBridge.lastPOSIXError())
            return
        }

        stateLock.lock()
        self.handle = mounted
        var probe = thlntfs_probe_info_t()
        if thlntfs_probe(&cfg, &probe) == 0 {
            self.cachedClusterSize = Int(max(512, probe.cluster_size))
        }
        stateLock.unlock()

        let root = NTFSItem(recordNumber: THLNTFS_ROOT_RECORD, itemType: .directory, virtualPath: "/")
        replyHandler(root, nil)
    }

    func deactivate(options: FSDeactivateOptions, replyHandler: @escaping ((any Error)?) -> Void) {
        closeHandle()
        replyHandler(nil)
    }

    func lookupItem(named name: FSFileName, inDirectory directory: FSItem, replyHandler: @escaping (FSItem?, FSFileName?, (any Error)?) -> Void) {
        guard let dir = directory as? NTFSItem, let nameStr = name.string else {
            replyHandler(nil, nil, NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL)))
            return
        }
        do {
            let vol = try requireHandle()
            var entry = thlntfs_dirent_t()
            var rawAttr = thlntfs_attr_t()
            let rc = nameStr.withCString { cName in
                thlntfs_lookup_in_dir(vol, dir.recordNumber, cName, &entry, &rawAttr)
            }
            guard rc == 0 else {
                replyHandler(nil, nil, RustNTFSBridge.lastPOSIXError(fallback: .ENOENT))
                return
            }
            let matchedName = RustNTFSBridge.extractCString(entry.name)
            let itemType: FSItem.ItemType = switch rawAttr.file_type {
            case UInt8(THLNTFS_FT_DIR.rawValue): .directory
            case UInt8(THLNTFS_FT_SYMLINK.rawValue): .symlink
            default: .file
            }
            let child = NTFSItem(
                recordNumber: rawAttr.record_number,
                itemType: itemType,
                virtualPath: dir.childPath(named: matchedName)
            )
            replyHandler(child, FSFileName(string: matchedName), nil)
        } catch {
            replyHandler(nil, nil, error)
        }
    }

    func createItem(named name: FSFileName, type: FSItem.ItemType, inDirectory directory: FSItem, attributes newAttributes: FSItem.SetAttributesRequest, replyHandler: @escaping (FSItem?, FSFileName?, (any Error)?) -> Void) {
        guard let dir = directory as? NTFSItem, let nameStr = name.string else {
            replyHandler(nil, nil, NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL)))
            return
        }
        guard type == .file || type == .directory else {
            replyHandler(nil, nil, NSError(domain: NSPOSIXErrorDomain, code: Int(ENOTSUP)))
            return
        }
        do {
            let vol = try requireHandle()
            var rawAttr = thlntfs_attr_t()
            let rec = dir.virtualPath.withCString { cParent in
                nameStr.withCString { cName in
                    thlntfs_create_item(vol, cParent, cName, type == .directory, &rawAttr)
                }
            }
            guard rec >= 0 else {
                replyHandler(nil, nil, RustNTFSBridge.lastPOSIXError(fallback: .EIO))
                return
            }
            let created = NTFSItem(
                recordNumber: UInt64(rec),
                itemType: type,
                virtualPath: dir.childPath(named: nameStr)
            )
            replyHandler(created, FSFileName(string: nameStr), nil)
        } catch {
            replyHandler(nil, nil, error)
        }
    }

    func createSymbolicLink(named name: FSFileName, inDirectory directory: FSItem, attributes newAttributes: FSItem.SetAttributesRequest, linkContents contents: FSFileName, replyHandler: @escaping (FSItem?, FSFileName?, (any Error)?) -> Void) {
        replyHandler(nil, nil, NSError(domain: NSPOSIXErrorDomain, code: Int(ENOTSUP)))
    }

    func createLink(to item: FSItem, named name: FSFileName, inDirectory directory: FSItem, replyHandler: @escaping (FSFileName?, (any Error)?) -> Void) {
        replyHandler(nil, NSError(domain: NSPOSIXErrorDomain, code: Int(ENOTSUP)))
    }

    func renameItem(_ item: FSItem, inDirectory sourceDirectory: FSItem, named sourceName: FSFileName, to newName: FSFileName, inDirectory destinationDirectory: FSItem, overItem: FSItem?, replyHandler: @escaping (FSFileName?, (any Error)?) -> Void) {
        guard let srcItem = item as? NTFSItem,
              let srcDir = sourceDirectory as? NTFSItem,
              let dstDir = destinationDirectory as? NTFSItem,
              let newStr = newName.string else {
            replyHandler(nil, NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL)))
            return
        }
        // 跨目录移动返回 EXDEV，使 Finder/系统安全触发跨目录拷贝后删除
        guard srcDir.recordNumber == dstDir.recordNumber else {
            replyHandler(nil, NSError(domain: NSPOSIXErrorDomain, code: Int(EXDEV)))
            return
        }
        do {
            let vol = try requireHandle()
            let oldPath = srcItem.virtualPath
            let rc = oldPath.withCString { cOld in
                newStr.withCString { cNew in
                    thlntfs_rename_item(vol, cOld, cNew, overItem != nil)
                }
            }
            guard rc == 0 else {
                replyHandler(nil, RustNTFSBridge.lastPOSIXError())
                return
            }
            srcItem.updateVirtualPath(dstDir.childPath(named: newStr))
            replyHandler(FSFileName(string: newStr), nil)
        } catch {
            replyHandler(nil, error)
        }
    }

    func removeItem(_ item: FSItem, named name: FSFileName, fromDirectory directory: FSItem, replyHandler: @escaping ((any Error)?) -> Void) {
        guard let ntfsItem = item as? NTFSItem else {
            replyHandler(NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL)))
            return
        }
        do {
            let vol = try requireHandle()
            let rc = ntfsItem.virtualPath.withCString { cPath in
                thlntfs_remove_item(vol, cPath, ntfsItem.itemType == .directory)
            }
            guard rc == 0 else {
                replyHandler(RustNTFSBridge.lastPOSIXError())
                return
            }
            replyHandler(nil)
        } catch {
            replyHandler(error)
        }
    }

    func getAttributes(_ desiredAttributes: FSItem.GetAttributesRequest, of item: FSItem, replyHandler: @escaping (FSItem.Attributes?, (any Error)?) -> Void) {
        guard let ntfsItem = item as? NTFSItem else {
            replyHandler(nil, NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL)))
            return
        }
        do {
            let vol = try requireHandle()
            var rawAttr = thlntfs_attr_t()
            guard thlntfs_stat_record(vol, ntfsItem.recordNumber, &rawAttr) == 0 else {
                replyHandler(nil, RustNTFSBridge.lastPOSIXError())
                return
            }
            let attrs = FSItem.Attributes()
            RustNTFSBridge.populateAttributes(rawAttr, into: attrs, wanted: desiredAttributes)
            replyHandler(attrs, nil)
        } catch {
            replyHandler(nil, error)
        }
    }

    func setAttributes(_ newAttributes: FSItem.SetAttributesRequest, on item: FSItem, replyHandler: @escaping (FSItem.Attributes?, (any Error)?) -> Void) {
        guard let ntfsItem = item as? NTFSItem else {
            replyHandler(nil, NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL)))
            return
        }
        do {
            let vol = try requireHandle()
            let path = ntfsItem.virtualPath
            if newAttributes.isValid(.size) {
                let rc = path.withCString { cPath in
                    thlntfs_truncate_path(vol, cPath, newAttributes.size)
                }
                guard rc >= 0 else {
                    replyHandler(nil, RustNTFSBridge.lastPOSIXError())
                    return
                }
                newAttributes.consumedAttributes.insert(.size)
            }

            let hasTimes = newAttributes.isValid(.accessTime) ||
                newAttributes.isValid(.modifyTime) ||
                newAttributes.isValid(.changeTime) ||
                newAttributes.isValid(.birthTime)
            if hasTimes {
                var aSec: Int64 = Int64(newAttributes.accessTime.tv_sec)
                var mSec: Int64 = Int64(newAttributes.modifyTime.tv_sec)
                var cSec: Int64 = Int64(newAttributes.changeTime.tv_sec)
                var crSec: Int64 = Int64(newAttributes.birthTime.tv_sec)
                let rc = path.withCString { cPath in
                    withUnsafePointer(to: &aSec) { ap in
                        withUnsafePointer(to: &mSec) { mp in
                            withUnsafePointer(to: &cSec) { cp in
                                withUnsafePointer(to: &crSec) { crp in
                                    thlntfs_set_times_path(
                                        vol,
                                        cPath,
                                        newAttributes.isValid(.accessTime) ? ap : nil,
                                        newAttributes.isValid(.modifyTime) ? mp : nil,
                                        newAttributes.isValid(.changeTime) ? cp : nil,
                                        newAttributes.isValid(.birthTime) ? crp : nil
                                    )
                                }
                            }
                        }
                    }
                }
                guard rc == 0 else {
                    replyHandler(nil, RustNTFSBridge.lastPOSIXError())
                    return
                }
            }

            var rawAttr = thlntfs_attr_t()
            guard thlntfs_stat_record(vol, ntfsItem.recordNumber, &rawAttr) == 0 else {
                replyHandler(nil, RustNTFSBridge.lastPOSIXError())
                return
            }
            let outAttrs = FSItem.Attributes()
            RustNTFSBridge.populateAttributes(rawAttr, into: outAttrs)
            replyHandler(outAttrs, nil)
        } catch {
            replyHandler(nil, error)
        }
    }

    func enumerateDirectory(_ directory: FSItem, startingAt cookie: FSDirectoryCookie, verifier: FSDirectoryVerifier, attributes: FSItem.GetAttributesRequest?, packer: FSDirectoryEntryPacker, replyHandler: @escaping (FSDirectoryVerifier, (any Error)?) -> Void) {
        guard let dir = directory as? NTFSItem else {
            replyHandler(FSDirectoryVerifier(rawValue: 0), NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL)))
            return
        }
        do {
            let vol = try requireHandle()
            final class PackerCtx {
                let vol: OpaquePointer
                let packer: FSDirectoryEntryPacker
                let attributes: FSItem.GetAttributesRequest?
                init(vol: OpaquePointer, packer: FSDirectoryEntryPacker, attributes: FSItem.GetAttributesRequest?) {
                    self.vol = vol
                    self.packer = packer
                    self.attributes = attributes
                }
            }
            let ctx = PackerCtx(vol: vol, packer: packer, attributes: attributes)
            let rc = withExtendedLifetime(ctx) {
                let opaque = Unmanaged.passUnretained(ctx).toOpaque()
                return thlntfs_readdir(vol, dir.recordNumber, cookie.rawValue, { rawCtx, entryPtr, nextCookie in
                    guard let rawCtx, let entryPtr else { return 0 }
                    let pctx = Unmanaged<PackerCtx>.fromOpaque(rawCtx).takeUnretainedValue()
                    let entry = entryPtr.pointee
                    let nameStr = RustNTFSBridge.extractCString(entry.name)
                    let itemType: FSItem.ItemType = switch entry.file_type {
                    case UInt8(THLNTFS_FT_DIR.rawValue): .directory
                    case UInt8(THLNTFS_FT_SYMLINK.rawValue): .symlink
                    default: .file
                    }
                    var fsAttrs: FSItem.Attributes?
                    if let req = pctx.attributes {
                        var rawAttr = thlntfs_attr_t()
                        if thlntfs_stat_record(pctx.vol, entry.record_number, &rawAttr) == 0 {
                            let built = FSItem.Attributes()
                            RustNTFSBridge.populateAttributes(rawAttr, into: built, wanted: req)
                            fsAttrs = built
                        }
                    }
                    let itemID: FSItem.Identifier = entry.record_number == THLNTFS_ROOT_RECORD
                        ? .rootDirectory
                        : (FSItem.Identifier(rawValue: entry.record_number) ?? .invalid)
                    let ok = pctx.packer.packEntry(
                        name: FSFileName(string: nameStr),
                        itemType: itemType,
                        itemID: itemID,
                        nextCookie: FSDirectoryCookie(rawValue: nextCookie),
                        attributes: fsAttrs
                    )
                    return ok ? 1 : 0
                }, opaque)
            }
            guard rc == 0 else {
                replyHandler(FSDirectoryVerifier(rawValue: 0), RustNTFSBridge.lastPOSIXError())
                return
            }
            replyHandler(FSDirectoryVerifier(rawValue: 1), nil)
        } catch {
            replyHandler(FSDirectoryVerifier(rawValue: 0), error)
        }
    }

    func readSymbolicLink(_ item: FSItem, replyHandler: @escaping (FSFileName?, (any Error)?) -> Void) {
        guard let ntfsItem = item as? NTFSItem else {
            replyHandler(nil, NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL)))
            return
        }
        do {
            let vol = try requireHandle()
            var buf = [CChar](repeating: 0, count: 4096)
            let len = ntfsItem.virtualPath.withCString { cPath in
                thlntfs_readlink_path(vol, cPath, &buf, buf.count)
            }
            guard len >= 0 else {
                replyHandler(nil, RustNTFSBridge.lastPOSIXError())
                return
            }
            replyHandler(FSFileName(string: String(cString: buf)), nil)
        } catch {
            replyHandler(nil, error)
        }
    }

    // MARK: - FSVolume.ReadWriteOperations

    func read(from item: FSItem, at offset: off_t, length: Int, into buffer: FSMutableFileDataBuffer, replyHandler: @escaping (Int, (any Error)?) -> Void) {
        guard let ntfsItem = item as? NTFSItem, offset >= 0 else {
            replyHandler(0, NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL)))
            return
        }
        do {
            let vol = try requireHandle()
            let toRead = min(length, buffer.length)
            var result: Int64 = 0
            buffer.withUnsafeMutableBytes { rawBuf in
                guard let dst = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    result = -1
                    return
                }
                result = thlntfs_read_record(vol, ntfsItem.recordNumber, UInt64(offset), dst, UInt64(toRead))
            }
            guard result >= 0 else {
                replyHandler(0, RustNTFSBridge.lastPOSIXError())
                return
            }
            replyHandler(Int(result), nil)
        } catch {
            replyHandler(0, error)
        }
    }

    func write(contents: Data, to item: FSItem, at offset: off_t, replyHandler: @escaping (Int, (any Error)?) -> Void) {
        guard let ntfsItem = item as? NTFSItem, offset >= 0 else {
            replyHandler(0, NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL)))
            return
        }
        do {
            let vol = try requireHandle()
            let written: Int64 = contents.withUnsafeBytes { rawBuf in
                let ptr = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self)
                return ntfsItem.virtualPath.withCString { cPath in
                    thlntfs_pwrite_path(vol, cPath, UInt64(offset), ptr, UInt64(contents.count))
                }
            }
            guard written >= 0 else {
                replyHandler(0, RustNTFSBridge.lastPOSIXError())
                return
            }
            replyHandler(Int(written), nil)
        } catch {
            replyHandler(0, error)
        }
    }
}
