import Foundation
import FSKit
import os.log

private let fsLog = Logger(subsystem: "com.never88gone.thlntfs.filesystem", category: "NTFSVolume")

/// FSKit 卷操作核心实现（全面支持挂载、卸载、目录枚举、属性读写、内容读写与增删改）
final class NTFSVolume: FSVolume, FSVolume.Operations, FSVolume.ReadWriteOperations, FSVolume.PathConfOperations, FSVolume.RenameOperations {
    private let device: BlockDeviceIO
    private var handle: OpaquePointer?
    private let stateLock = NSLock()
    private let isReadOnlyRequested: Bool
    private let requireFormattedOnActivate: Bool
    private var isVolumeReadOnly: Bool
    private var cachedClusterSize: Int = 4096
    private var itemsByRecord: [UInt64: NTFSItem] = [:]

    init(
        volumeID: FSVolume.Identifier,
        volumeName: FSFileName,
        device: BlockDeviceIO,
        readOnly: Bool,
        requireFormattedOnActivate: Bool = false
    ) {
        self.device = device
        self.isReadOnlyRequested = readOnly || !device.isWritable
        self.requireFormattedOnActivate = requireFormattedOnActivate
        self.isVolumeReadOnly = self.isReadOnlyRequested
        super.init(volumeID: volumeID, volumeName: volumeName)
    }

    deinit {
        closeHandle()
    }

    private func closeHandle() {
        stateLock.lock()
        let h = handle
        handle = nil
        itemsByRecord.removeAll()
        stateLock.unlock()
        if let h {
            thlntfs_volume_unmount(h)
        }
    }

    private func cachedOrNewItem(recordNumber: UInt64, itemType: FSItem.ItemType, virtualPath: String) -> NTFSItem {
        stateLock.lock()
        defer { stateLock.unlock() }
        if let existing = itemsByRecord[recordNumber] {
            existing.updateVirtualPath(virtualPath)
            return existing
        }
        let item = NTFSItem(recordNumber: recordNumber, itemType: itemType, virtualPath: virtualPath)
        itemsByRecord[recordNumber] = item
        return item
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

    #if compiler(>=6.4)
    @available(macOS 26.4, *)
    var requestedMountOptions: FSVolume.MountOptions {
        stateLock.lock()
        let ro = isVolumeReadOnly
        stateLock.unlock()
        return ro ? .readOnly : []
    }
    #endif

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
        if let ntfsItem = item as? NTFSItem {
            stateLock.lock()
            let removeCached = {
                if self.itemsByRecord[ntfsItem.recordNumber] === ntfsItem {
                    self.itemsByRecord.removeValue(forKey: ntfsItem.recordNumber)
                }
            }
            #if compiler(>=6.4)
            if #available(macOS 27.0, *) {
                _ = ntfsItem.tryReclaim {
                    removeCached()
                }
            } else {
                removeCached()
            }
            #else
            removeCached()
            #endif
            stateLock.unlock()
        }
        replyHandler(nil)
    }

    // MARK: - FSVolume.Operations

    func activate(options: FSTaskOptions, replyHandler: @escaping (FSItem?, (any Error)?) -> Void) {
        if requireFormattedOnActivate {
            do {
                _ = try RustNTFSBridge.probe(device: device)
            } catch {
                replyHandler(nil, error)
                return
            }
        }
        let forceRO = isReadOnlyRequested || options.taskOptions.contains("--rdonly") || options.taskOptions.contains("-r")
        var cfg = device.makeConfig(allowWrite: !forceRO)
        // 默认开启 $LogFile 安全日志回放，避免 Windows 非正常弹出后直接降级只读
        var volPtr = thlntfs_volume_mount(&cfg, forceRO, !forceRO)
        // 若因严重脏标志仍拒绝 RW 挂载，安全回退只读保护原盘数据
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
        self.isVolumeReadOnly = forceRO || thlntfs_volume_is_readonly(mounted)
        var probe = thlntfs_probe_info_t()
        if thlntfs_probe(&cfg, &probe) == 0 {
            self.cachedClusterSize = Int(max(512, probe.cluster_size))
        }
        stateLock.unlock()

        let root = cachedOrNewItem(recordNumber: THLNTFS_ROOT_RECORD, itemType: .directory, virtualPath: "/")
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
            let child = cachedOrNewItem(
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
            let childPath = dir.childPath(named: nameStr)
            try? RustNTFSBridge.applyAttributes(
                newAttributes,
                toRecord: UInt64(rec),
                fallbackPath: childPath,
                onVolume: vol
            )
            let created = cachedOrNewItem(
                recordNumber: UInt64(rec),
                itemType: type,
                virtualPath: childPath
            )
            replyHandler(created, FSFileName(string: nameStr), nil)
        } catch {
            replyHandler(nil, nil, error)
        }
    }

    func createSymbolicLink(named name: FSFileName, inDirectory directory: FSItem, attributes newAttributes: FSItem.SetAttributesRequest, linkContents contents: FSFileName, replyHandler: @escaping (FSItem?, FSFileName?, (any Error)?) -> Void) {
        guard let dir = directory as? NTFSItem,
              let nameStr = name.string,
              let targetStr = contents.string ?? String(data: contents.data, encoding: .utf8),
              !targetStr.isEmpty else {
            replyHandler(nil, nil, NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL)))
            return
        }
        do {
            let vol = try requireHandle()
            var rawAttr = thlntfs_attr_t()
            let rec = dir.virtualPath.withCString { cParent in
                nameStr.withCString { cName in
                    targetStr.withCString { cTarget in
                        thlntfs_create_symlink(vol, cParent, cName, cTarget, &rawAttr)
                    }
                }
            }
            guard rec >= 0 else {
                replyHandler(nil, nil, RustNTFSBridge.lastPOSIXError(fallback: .EIO))
                return
            }
            let childPath = dir.childPath(named: nameStr)
            try? RustNTFSBridge.applyAttributes(
                newAttributes,
                toRecord: UInt64(rec),
                fallbackPath: childPath,
                onVolume: vol
            )
            let created = cachedOrNewItem(
                recordNumber: UInt64(rec),
                itemType: .symlink,
                virtualPath: childPath
            )
            replyHandler(created, FSFileName(string: nameStr), nil)
        } catch {
            replyHandler(nil, nil, error)
        }
    }

    func createLink(to item: FSItem, named name: FSFileName, inDirectory directory: FSItem, replyHandler: @escaping (FSFileName?, (any Error)?) -> Void) {
        guard let srcItem = item as? NTFSItem,
              let dstDir = directory as? NTFSItem,
              let nameStr = name.string else {
            replyHandler(nil, NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL)))
            return
        }
        guard srcItem.itemType != .directory else {
            replyHandler(nil, NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM)))
            return
        }
        do {
            let vol = try requireHandle()
            var rawAttr = thlntfs_attr_t()
            let rec = srcItem.virtualPath.withCString { cExisting in
                dstDir.virtualPath.withCString { cParent in
                    nameStr.withCString { cName in
                        thlntfs_create_link(vol, srcItem.recordNumber, cExisting, cParent, cName, &rawAttr)
                    }
                }
            }
            guard rec >= 0 else {
                replyHandler(nil, RustNTFSBridge.lastPOSIXError(fallback: .EIO))
                return
            }
            _ = thlntfs_volume_sync(vol)
            replyHandler(FSFileName(string: nameStr), nil)
        } catch {
            replyHandler(nil, error)
        }
    }

    func renameItem(_ item: FSItem, inDirectory sourceDirectory: FSItem, named sourceName: FSFileName, to newName: FSFileName, inDirectory destinationDirectory: FSItem, overItem: FSItem?, replyHandler: @escaping (FSFileName?, (any Error)?) -> Void) {
        guard let srcItem = item as? NTFSItem,
              let srcDir = sourceDirectory as? NTFSItem,
              let dstDir = destinationDirectory as? NTFSItem,
              let newStr = newName.string else {
            replyHandler(nil, NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL)))
            return
        }
        do {
            let vol = try requireHandle()
            let oldPath = sourceName.string.map { srcDir.childPath(named: $0) } ?? srcItem.virtualPath
            let rc: Int32
            if srcDir.recordNumber == dstDir.recordNumber {
                rc = oldPath.withCString { cOld in
                    newStr.withCString { cNew in
                        thlntfs_rename_item(vol, cOld, cNew, overItem != nil)
                    }
                }
            } else {
                let dstParentPath = dstDir.virtualPath
                rc = oldPath.withCString { cOld in
                    dstParentPath.withCString { cDstParent in
                        newStr.withCString { cNew in
                            thlntfs_move_item(vol, cOld, cDstParent, cNew, overItem != nil)
                        }
                    }
                }
            }
            guard rc == 0 else {
                replyHandler(nil, RustNTFSBridge.lastPOSIXError())
                return
            }
            if let dstItem = overItem as? NTFSItem, dstItem.recordNumber != srcItem.recordNumber {
                stateLock.lock()
                if itemsByRecord[dstItem.recordNumber] === dstItem {
                    itemsByRecord.removeValue(forKey: dstItem.recordNumber)
                }
                stateLock.unlock()
            }
            srcItem.updateVirtualPath(dstDir.childPath(named: newStr))
            _ = thlntfs_volume_sync(vol)
            replyHandler(FSFileName(string: newStr), nil)
        } catch {
            replyHandler(nil, error)
        }
    }

    func removeItem(_ item: FSItem, named name: FSFileName, fromDirectory directory: FSItem, replyHandler: @escaping ((any Error)?) -> Void) {
        guard let ntfsItem = item as? NTFSItem else {
            fsLog.error("removeItem invalid item")
            replyHandler(NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL)))
            return
        }
        let targetPath: String = {
            if let parentDir = directory as? NTFSItem, let nameStr = name.string {
                return parentDir.childPath(named: nameStr)
            }
            return ntfsItem.virtualPath
        }()
        do {
            let vol = try requireHandle()
            let rc = targetPath.withCString { cPath in
                thlntfs_remove_item(vol, cPath, ntfsItem.itemType == .directory)
            }
            if rc != 0 {
                let err = RustNTFSBridge.lastPOSIXError()
                fsLog.error("removeItem failed path=\(targetPath, privacy: .public) isDir=\(ntfsItem.itemType == .directory) err=\(err.localizedDescription, privacy: .public)")
                replyHandler(err)
                return
            }
            stateLock.lock()
            if itemsByRecord[ntfsItem.recordNumber] === ntfsItem {
                itemsByRecord.removeValue(forKey: ntfsItem.recordNumber)
            }
            stateLock.unlock()
            _ = thlntfs_volume_sync(vol)
            replyHandler(nil)
        } catch {
            fsLog.error("removeItem exception=\(error.localizedDescription, privacy: .public)")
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
            try RustNTFSBridge.applyAttributes(
                newAttributes,
                toRecord: ntfsItem.recordNumber,
                fallbackPath: ntfsItem.virtualPath,
                onVolume: vol
            )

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
                    var resolvedType = itemType
                    if let req = pctx.attributes {
                        var rawAttr = thlntfs_attr_t()
                        if thlntfs_stat_record(pctx.vol, entry.record_number, &rawAttr) == 0 {
                            let built = FSItem.Attributes()
                            RustNTFSBridge.populateAttributes(rawAttr, into: built, wanted: req)
                            fsAttrs = built
                            if rawAttr.file_type == UInt8(THLNTFS_FT_SYMLINK.rawValue) {
                                resolvedType = .symlink
                            }
                        }
                    }
                    let itemID: FSItem.Identifier = entry.record_number == THLNTFS_ROOT_RECORD
                        ? .rootDirectory
                        : (FSItem.Identifier(rawValue: entry.record_number) ?? .invalid)
                    let ok = pctx.packer.packEntry(
                        name: FSFileName(string: nameStr),
                        itemType: resolvedType,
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
                thlntfs_readlink_record(vol, ntfsItem.recordNumber, cPath, &buf, buf.count)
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
                    thlntfs_pwrite_record(vol, ntfsItem.recordNumber, cPath, UInt64(offset), ptr, UInt64(contents.count))
                }
            }
            guard written >= 0 else {
                let err = RustNTFSBridge.lastPOSIXError()
                fsLog.error("write failed path=\(ntfsItem.virtualPath, privacy: .public) offset=\(offset) len=\(contents.count) code=\(err.code) msg=\(err.localizedDescription, privacy: .public)")
                replyHandler(0, err)
                return
            }
            replyHandler(Int(written), nil)
        } catch {
            replyHandler(0, error)
        }
    }

    // MARK: - FSVolume.RenameOperations

    func setVolumeName(_ name: FSFileName, replyHandler: @escaping (FSFileName?, (any Error)?) -> Void) {
        guard let label = name.string else {
            replyHandler(nil, NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL)))
            return
        }
        do {
            let vol = try requireHandle()
            let rc = label.withCString { cLabel in
                thlntfs_set_volume_label(vol, cLabel)
            }
            guard rc == 0 else {
                replyHandler(nil, RustNTFSBridge.lastPOSIXError())
                return
            }
            replyHandler(FSFileName(string: label), nil)
        } catch {
            replyHandler(nil, error)
        }
    }
}
