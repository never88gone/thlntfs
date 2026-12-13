import Foundation
import AppKit
import IOKit
import DiskArbitration

/// 负责通过 Apple IOKit (`IOMedia`) 与 `DiskArbitration` 探测真实物理磁盘与分区的扫描器（完全兼容 App Sandbox，零虚假数据）
@MainActor
public final class SystemDiskScanner: ObservableObject {
    @Published public private(set) var physicalPartitions: [DiskPartition] = []
    @Published public private(set) var isScanning: Bool = false
    @Published public private(set) var lastScanError: String?

    public init() {}

    /// 当前进程是否处于 App Sandbox 隔离环境
    public nonisolated static var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    /// 执行全量物理磁盘扫描（外置分区 + 真实系统启动盘）
    public func scan() async -> [DiskPartition] {
        isScanning = true
        lastScanError = nil

        let partitions = await Task.detached(priority: .userInitiated) {
            Self.performNativeScan()
        }.value

        self.physicalPartitions = partitions
        self.isScanning = false
        return partitions
    }

    /// 安全卸载并推出外置磁盘卷（沙盒环境下直接使用原生 `NSWorkspace.shared.unmountAndEjectDevice`）
    public func unmount(partition: DiskPartition) async -> Bool {
        guard !partition.isInternal else { return false }
        guard AppConstants.validateDevice(partition.bsdName) else { return false }

        if let mp = partition.mountPoint, !mp.isEmpty {
            let url = URL(fileURLWithPath: mp)
            do {
                try await NSWorkspace.shared.unmountAndEjectDevice(at: url)
                lastScanError = nil
                return true
            } catch {
                if Self.isSandboxed {
                    lastScanError = error.localizedDescription
                    return false
                }
            }
        }

        guard !Self.isSandboxed else {
            lastScanError = L10n.text(
                "未挂载或无有效挂载点，无法在沙盒内执行推出操作",
                en: "Volume has no active mount point to eject inside App Sandbox."
            )
            return false
        }

        let res = await Task.detached(priority: .userInitiated) {
            Self.runCommand("/usr/sbin/diskutil", arguments: ["unmount", partition.bsdName])
        }.value
        if res.status != 0 {
            lastScanError = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
            return false
        }
        return true
    }

    /// 以非沙盒环境调用系统命令尝试读写挂载；沙盒环境下如实返回受限提示，不进行假成功演戏
    public func mount(partition: DiskPartition) async -> Bool {
        guard !partition.isInternal else { return false }
        guard AppConstants.validateDevice(partition.bsdName) else { return false }

        if partition.fileSystem.isNTFS {
            let outcome = await Self.mountNTFSReadWrite(bsdName: partition.bsdName, preferredLabel: partition.label)
            lastScanError = outcome.success ? nil : outcome.errorMessage
            return outcome.success && !outcome.isReadOnly
        }

        if Self.isSandboxed {
            lastScanError = "App Sandbox restricts raw disk mount commands; please mount via Finder or Disk Utility."
            return false
        }

        return await Task.detached(priority: .userInitiated) {
            let res = Self.runCommand("/usr/sbin/diskutil", arguments: ["mount", partition.bsdName])
            return res.status == 0
        }.value
    }

    /// 尝试读写挂载 NTFS 分区（非沙盒模式下可用；沙盒下不伪装能力，若无法重挂则清晰返回原因）
    public nonisolated static func mountNTFSReadWrite(
        bsdName: String,
        preferredLabel: String
    ) async -> (success: Bool, mountPoint: String?, isReadOnly: Bool, errorMessage: String?) {
        guard AppConstants.validateDevice(bsdName) else {
            return (false, nil, true, "无效的磁盘设备标识: \(bsdName)")
        }
        if isSandboxed {
            if let existing = currentMountInfoFromDADisk(bsdName: bsdName), !existing.isReadOnly && existing.fstype != "ntfs" {
                return (true, existing.mountPoint, false, nil)
            }
            return (
                false,
                nil,
                true,
                L10n.text(
                    "App Sandbox 环境下无法直接执行系统底层重挂，请弹出后重新接入设备以由系统自动通过 THLNTFS 读写挂载。",
                    en: "Inside App Sandbox, direct low-level remount is restricted. Reconnect the drive or mount via Finder/Disk Utility so macOS mounts it with THLNTFS."
                )
            )
        }
        return await Task.detached(priority: .userInitiated) {
            if let existing = currentMountInfo(forBSDName: bsdName) {
                if !existing.isReadOnly && existing.fstype != "ntfs" {
                    return (true, existing.mountPoint, false, nil)
                }
                let umountRes = runCommand("/usr/sbin/diskutil", arguments: ["unmount", bsdName])
                if umountRes.status != 0 {
                    let msg = umountRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    return (false, existing.mountPoint, true, msg.isEmpty ? "无法卸载原只读卷 \(bsdName)" : msg)
                }
            }

            let diskutilMount = runCommand("/usr/sbin/diskutil", arguments: ["mount", bsdName])
            if diskutilMount.status == 0, let mounted = currentMountInfo(forBSDName: bsdName) {
                if !mounted.isReadOnly {
                    return (true, mounted.mountPoint, false, nil)
                }
                _ = runCommand("/usr/sbin/diskutil", arguments: ["unmount", bsdName])
            }

            let safeName = sanitizedMountFolderName(preferredLabel.isEmpty ? bsdName : preferredLabel)
            let candidates = candidateMountDirectories(folderName: safeName)
            var lastMountError = diskutilMount.output.trimmingCharacters(in: .whitespacesAndNewlines)

            for dirURL in candidates {
                do {
                    try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
                } catch {
                    lastMountError = error.localizedDescription
                    continue
                }
                let fskitMount = runCommand(
                    "/sbin/mount",
                    arguments: ["-F", "-t", "thlntfs", "/dev/\(bsdName)", dirURL.path]
                )
                if fskitMount.status == 0 {
                    let probed = probeStatFS(atPath: dirURL.path)
                    let ro = probed?.isReadOnly ?? false
                    return (true, dirURL.path, ro, ro ? "卷当前处于只读保护状态（可能存在脏日志或物理只读）" : nil)
                }
                let errOut = fskitMount.output.trimmingCharacters(in: .whitespacesAndNewlines)
                if !errOut.isEmpty {
                    lastMountError = errOut
                }
            }

            let detail = lastMountError.isEmpty ? "mount -F -t thlntfs 执行失败" : lastMountError
            return (false, nil, true, detail)
        }.value
    }

    /// 统一判定分区是否为 NTFS（优先依据内核 statfs 挂载类型，防止 MBR 0x07 与 ExFAT 互相混淆）
    public nonisolated static func isNTFS(diskutilInfo info: [String: Any], statfsType: String?) -> Bool {
        if let fstype = statfsType?.lowercased(), !fstype.isEmpty {
            if fstype.contains("thlntfs") || fstype == "ntfs" {
                return true
            }
            if fstype == "exfat" || fstype == "msdos" || fstype == "apfs" || fstype == "hfs" {
                return false
            }
        }
        let fsName = (info["FilesystemName"] as? String ?? (info["FilesystemType"] as? String ?? "")).lowercased()
        let contentHint = (info["Content"] as? String ?? "").lowercased()
        if fsName.contains("exfat") || fsName.contains("fat32") || fsName.contains("msdos") {
            return false
        }
        return fsName.contains("ntfs") || fsName.contains("thlntfs") || contentHint.contains("ntfs")
    }

    public nonisolated static func probeStatFS(atPath path: String) -> (fstype: String, isReadOnly: Bool, bsdName: String?, totalBytes: Int64, freeBytes: Int64)? {
        var st = statfs()
        guard path.withCString({ statfs($0, &st) }) == 0 else { return nil }
        let fstype = withUnsafeBytes(of: st.f_fstypename) { raw -> String in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else { return "" }
            return String(cString: ptr)
        }
        let fromName = withUnsafeBytes(of: st.f_mntfromname) { raw -> String in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else { return "" }
            return String(cString: ptr)
        }
        let bsd = fromName.hasPrefix("/dev/") ? String(fromName.dropFirst(5)) : nil
        let isRO = (UInt32(st.f_flags) & UInt32(MNT_RDONLY)) != 0
        let total = Int64(st.f_blocks) &* Int64(st.f_bsize)
        let free = Int64(st.f_bavail) &* Int64(st.f_bsize)
        return (fstype.lowercased(), isRO, bsd, total, free)
    }

    // MARK: - 原生 IOKit + DiskArbitration 扫描核心

    private struct IOMediaRecord {
        let bsdName: String
        let whole: Bool
        let leaf: Bool
        let size: Int64
        let content: String
    }

    public nonisolated static func performNativeScan() -> [DiskPartition] {
        guard let session = DASessionCreate(kCFAllocatorDefault) else {
            return []
        }

        let mediaRecords = enumerateIOMediaRecords()
        var wholeDiskByBSD: [String: IOMediaRecord] = [:]
        var leafSlicesByWhole: [String: [IOMediaRecord]] = [:]

        for rec in mediaRecords {
            if rec.whole {
                wholeDiskByBSD[rec.bsdName] = rec
            }
            if rec.leaf, let parentWhole = wholeDiskName(for: rec.bsdName), rec.bsdName != parentWhole {
                leafSlicesByWhole[parentWhole, default: []].append(rec)
            }
        }

        var result: [DiskPartition] = []
        var seenBSDs = Set<String>()

        // 1. 扫描所有外置物理分区（包含未挂载分区、系统只读挂载及 THLNTFS 读写挂载）
        let externalLeafs = mediaRecords
            .filter { $0.leaf && AppConstants.validateDevice($0.bsdName) }
            .sorted { $0.bsdName.localizedStandardCompare($1.bsdName) == .orderedAscending }

        for rec in externalLeafs {
            guard !seenBSDs.contains(rec.bsdName) else { continue }
            guard let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, rec.bsdName),
                  let desc = DADiskCopyDescription(disk) as? [String: Any] else {
                continue
            }

            if (desc[kDADiskDescriptionDeviceInternalKey as String] as? Bool) == true {
                continue
            }

            let mountURL = desc[kDADiskDescriptionVolumePathKey as String] as? URL
            let mountPath = mountURL?.path
            if let mp = mountPath, mp.contains("CoreSimulator") || mp.contains("cryptex") {
                continue
            }

            let statInfo = mountPath.flatMap { probeStatFS(atPath: $0) }
            let volumeKind = (desc[kDADiskDescriptionVolumeKindKey as String] as? String)?.lowercased()
            let contentHint = (desc[kDADiskDescriptionMediaContentKey as String] as? String) ?? rec.content
            let busStr = (desc[kDADiskDescriptionDeviceProtocolKey as String] as? String) ?? "USB"
            let mediaName = (desc[kDADiskDescriptionMediaNameKey as String] as? String) ?? ""
            let isMountable = (desc[kDADiskDescriptionVolumeMountableKey as String] as? Bool) ?? false

            // 过滤掉 EFI 系统小分区作为侧边栏主卷展示（它依然会在全盘物理分区图谱切片里呈现）
            if contentHint.caseInsensitiveCompare("C12A7328-F81F-11D2-BA4B-00A0C93EC93B") == .orderedSame ||
               mediaName.localizedCaseInsensitiveContains("EFI System Partition") {
                continue
            }
            if !isMountable && mountPath == nil && !contentHint.localizedCaseInsensitiveContains("NTFS") {
                continue
            }

            let isNTFS = Self.isNTFS(
                diskutilInfo: [
                    "FilesystemName": volumeKind ?? "",
                    "Content": contentHint
                ],
                statfsType: statInfo?.fstype ?? volumeKind
            )

            // 过滤非 NTFS 的软件 DMG 虚拟镜像，但放行真实外置盘与 NTFS 测试镜像
            if !isNTFS && (busStr.localizedCaseInsensitiveContains("Disk Image") ||
                           busStr.localizedCaseInsensitiveContains("Virtual")) {
                continue
            }

            seenBSDs.insert(rec.bsdName)

            let rawLabel = (desc[kDADiskDescriptionVolumeNameKey as String] as? String) ?? ""
            let label = rawLabel.isEmpty ? rec.bsdName : rawLabel
            let mediaSize = (desc[kDADiskDescriptionMediaSizeKey as String] as? Int64) ?? rec.size

            var total = mediaSize
            var free: Int64 = 0
            if let statInfo {
                if statInfo.totalBytes > 0 { total = statInfo.totalBytes }
                free = statInfo.freeBytes
            } else if let mp = mountPath,
                      let vals = try? URL(fileURLWithPath: mp).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]) {
                if let vt = vals.volumeTotalCapacity { total = Int64(vt) }
                if let vf = vals.volumeAvailableCapacity { free = Int64(vf) }
            }

            let uuidStr = extractUUIDString(from: desc) ?? rec.bsdName
            let effectiveFS = (statInfo?.fstype ?? volumeKind ?? "").lowercased()
            let fileSystem = mapFileSystemType(isNTFS: isNTFS, fstype: effectiveFS, contentHint: contentHint)
            let isMounted = mountPath != nil && !(mountPath?.isEmpty ?? true)
            let isReadOnly = statInfo?.isReadOnly ?? ((desc[kDADiskDescriptionMediaWritableKey as String] as? Bool) == false)
            let mountedByAppleRO = isMounted && isNTFS && isReadOnly && (effectiveFS == "ntfs")
            let wholeBSD = wholeDiskName(for: rec.bsdName) ?? rec.bsdName
            let wholeDisk = wholeDiskByBSD[wholeBSD]
            let scheme = readablePartitionScheme(wholeDisk?.content ?? contentHint)
            let slices = buildPartitionSlices(
                wholeBSD: wholeBSD,
                currentBSD: rec.bsdName,
                leafRecords: leafSlicesByWhole[wholeBSD] ?? [rec],
                session: session
            )
            let model = (desc[kDADiskDescriptionDeviceModelKey as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let spotlightOff = mountPath.map { FileManager.default.fileExists(atPath: "\($0)/.metadata_never_index") } ?? false

            result.append(DiskPartition(
                id: rec.bsdName,
                bsdName: rec.bsdName,
                label: label,
                fileSystem: fileSystem,
                totalBytes: total,
                freeBytes: free,
                mountPoint: mountPath,
                isMounted: isMounted,
                isReadOnly: isReadOnly,
                isDirty: isNTFS && isReadOnly && isMounted && effectiveFS != "ntfs",
                busProtocol: mapBusProtocol(busStr),
                uuid: uuidStr,
                isInternal: false,
                spotlightDisabled: spotlightOff,
                partitionScheme: scheme,
                physicalDiskTotalBytes: wholeDisk?.size ?? total,
                siblingPartitions: slices,
                deviceModel: model,
                mountedByAppleReadOnlyNTFS: mountedByAppleRO
            ))
        }

        // 2. 探测真实系统启动盘（通过 / 获取真实 BSD 标识、容量、APFS 容器及 UUID，绝不伪造）
        if let internalPart = probeRealInternalRootDisk(
            session: session,
            wholeDiskByBSD: wholeDiskByBSD,
            leafSlicesByWhole: leafSlicesByWhole
        ) {
            result.append(internalPart)
        }

        return result
    }

    private nonisolated static func enumerateIOMediaRecords() -> [IOMediaRecord] {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMedia"), &iter) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iter) }

        var records: [IOMediaRecord] = []
        var obj = IOIteratorNext(iter)
        while obj != 0 {
            var dict: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(obj, &dict, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let props = dict?.takeRetainedValue() as? [String: Any],
               let bsd = props["BSD Name"] as? String {
                records.append(IOMediaRecord(
                    bsdName: bsd,
                    whole: (props["Whole"] as? Bool) ?? false,
                    leaf: (props["Leaf"] as? Bool) ?? false,
                    size: (props["Size"] as? NSNumber)?.int64Value ?? 0,
                    content: (props["Content"] as? String) ?? ""
                ))
            }
            IOObjectRelease(obj)
            obj = IOIteratorNext(iter)
        }
        return records
    }

    private nonisolated static func probeRealInternalRootDisk(
        session: DASession,
        wholeDiskByBSD: [String: IOMediaRecord],
        leafSlicesByWhole: [String: [IOMediaRecord]]
    ) -> DiskPartition? {
        let rootURL = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeUUIDStringKey,
            .volumeIsReadOnlyKey
        ]
        guard let values = try? rootURL.resourceValues(forKeys: keys) else {
            return nil
        }

        var bsdName = "disk0s1"
        var protocolStr = "Apple Fabric"
        var model = ""
        var daUUID = values.volumeUUIDString ?? ""

        if let daDisk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, rootURL as CFURL),
           let rawBSD = DADiskGetBSDName(daDisk) {
            bsdName = String(cString: rawBSD)
            if let desc = DADiskCopyDescription(daDisk) as? [String: Any] {
                if let proto = desc[kDADiskDescriptionDeviceProtocolKey as String] as? String {
                    protocolStr = proto
                }
                if let m = desc[kDADiskDescriptionDeviceModelKey as String] as? String {
                    model = m.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if let u = extractUUIDString(from: desc) {
                    daUUID = u
                }
            }
        } else if let statRoot = probeStatFS(atPath: "/"), let sBsd = statRoot.bsdName {
            bsdName = sBsd
        }

        let name = values.volumeName ?? "Macintosh HD"
        let total = Int64(values.volumeTotalCapacity ?? 0)
        let free: Int64
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            free = important
        } else {
            free = Int64(values.volumeAvailableCapacity ?? 0)
        }
        guard total > 0 else { return nil }

        let wholeBSD = wholeDiskName(for: bsdName) ?? bsdName
        let wholeDisk = wholeDiskByBSD[wholeBSD]
        let containerSize = wholeDisk?.size ?? total
        let slices = [
            PartitionSlice(
                bsdName: bsdName,
                label: name,
                typeName: "APFS",
                sizeBytes: total,
                isCurrent: true,
                isSystemReserved: false
            )
        ]

        return DiskPartition(
            id: "internal_\(bsdName)",
            bsdName: bsdName,
            label: name,
            fileSystem: .apfs,
            totalBytes: total,
            freeBytes: free,
            mountPoint: "/",
            isMounted: true,
            isReadOnly: values.volumeIsReadOnly ?? true,
            isDirty: false,
            busProtocol: mapBusProtocol(protocolStr),
            uuid: daUUID,
            isInternal: true,
            spotlightDisabled: false,
            partitionScheme: readablePartitionScheme(wholeDisk?.content ?? "GUID_partition_scheme"),
            physicalDiskTotalBytes: max(containerSize, total),
            siblingPartitions: slices,
            deviceModel: model
        )
    }

    private nonisolated static func buildPartitionSlices(
        wholeBSD: String,
        currentBSD: String,
        leafRecords: [IOMediaRecord],
        session: DASession
    ) -> [PartitionSlice] {
        var slices: [PartitionSlice] = []
        for slice in leafRecords.sorted(by: { $0.bsdName.localizedStandardCompare($1.bsdName) == .orderedAscending }) {
            let desc = DADiskCreateFromBSDName(kCFAllocatorDefault, session, slice.bsdName)
                .flatMap { DADiskCopyDescription($0) as? [String: Any] }
            let rawName = (desc?[kDADiskDescriptionVolumeNameKey as String] as? String) ?? ""
            let mediaName = (desc?[kDADiskDescriptionMediaNameKey as String] as? String) ?? ""
            let content = (desc?[kDADiskDescriptionMediaContentKey as String] as? String) ?? slice.content
            let kind = (desc?[kDADiskDescriptionVolumeKindKey as String] as? String) ?? ""

            let isEFI = content.caseInsensitiveCompare("C12A7328-F81F-11D2-BA4B-00A0C93EC93B") == .orderedSame ||
                        mediaName.localizedCaseInsensitiveContains("EFI")
            let label = !rawName.isEmpty ? rawName : (isEFI ? "EFI" : slice.bsdName)
            let typeName = isEFI ? "EFI" : (!kind.isEmpty ? kind.uppercased() : shortTypeLabel(content))
            slices.append(PartitionSlice(
                bsdName: slice.bsdName,
                label: label,
                typeName: typeName,
                sizeBytes: slice.size,
                isCurrent: slice.bsdName == currentBSD,
                isSystemReserved: isEFI
            ))
        }
        return slices
    }

    private nonisolated static func wholeDiskName(for bsdName: String) -> String? {
        guard let range = bsdName.range(of: #"^disk[0-9]+"#, options: .regularExpression) else {
            return nil
        }
        return String(bsdName[range])
    }

    private nonisolated static func extractUUIDString(from desc: [String: Any]) -> String? {
        if let cfUUID = desc[kDADiskDescriptionVolumeUUIDKey as String] {
            let uuidRef = cfUUID as! CFUUID
            return CFUUIDCreateString(kCFAllocatorDefault, uuidRef) as String?
        }
        if let cfUUID = desc[kDADiskDescriptionMediaUUIDKey as String] {
            let uuidRef = cfUUID as! CFUUID
            return CFUUIDCreateString(kCFAllocatorDefault, uuidRef) as String?
        }
        return nil
    }

    private nonisolated static func readablePartitionScheme(_ raw: String) -> String {
        switch raw {
        case "FDisk_partition_scheme":
            return "MBR (FDisk)"
        case "GUID_partition_scheme":
            return "GUID Partition Table (GPT)"
        case "Apple_partition_scheme":
            return "Apple Partition Map"
        case "EF57347C-0000-11AA-AA11-00306543ECAC":
            return "APFS Container (GPT)"
        default:
            return raw.isEmpty ? "Partitioned Disk" : raw
        }
    }

    private nonisolated static func shortTypeLabel(_ content: String) -> String {
        if content.contains("NTFS") || content == "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7" {
            return "Windows Data"
        }
        if content == "41504653-0000-11AA-AA11-00306543ECAC" {
            return "APFS"
        }
        return content
    }

    private nonisolated static func mapFileSystemType(isNTFS: Bool, fstype: String, contentHint: String) -> DiskPartition.FileSystemType {
        if isNTFS { return .ntfs }
        if fstype.contains("exfat") { return .exfat }
        if fstype.contains("msdos") || fstype.contains("fat") { return .fat32 }
        if fstype.contains("apfs") || contentHint == "41504653-0000-11AA-AA11-00306543ECAC" { return .apfs }
        if fstype.contains("hfs") { return .hfsPlus }
        return .unknown
    }

    private nonisolated static func mapBusProtocol(_ raw: String) -> DiskPartition.BusProtocol {
        let lower = raw.lowercased()
        if lower.contains("usb") { return .usb }
        if lower.contains("thunderbolt") { return .thunderbolt }
        if lower.contains("apple fabric") { return .appleFabric }
        if lower.contains("pci") { return .pcie }
        if lower.contains("nvme") { return .nvme }
        if lower.contains("disk image") || lower.contains("virtual") { return .virtual }
        return .unknown
    }

    private nonisolated static func currentMountInfoFromDADisk(bsdName: String) -> (mountPoint: String, fstype: String, isReadOnly: Bool)? {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, bsdName),
              let desc = DADiskCopyDescription(disk) as? [String: Any],
              let url = desc[kDADiskDescriptionVolumePathKey as String] as? URL else {
            return nil
        }
        let stat = probeStatFS(atPath: url.path)
        let kind = (desc[kDADiskDescriptionVolumeKindKey as String] as? String)?.lowercased()
        let ro = stat?.isReadOnly ?? ((desc[kDADiskDescriptionMediaWritableKey as String] as? Bool) == false)
        return (url.path, stat?.fstype ?? kind ?? "ntfs", ro)
    }

    private nonisolated static func currentMountInfo(forBSDName bsdName: String) -> (mountPoint: String, fstype: String, isReadOnly: Bool)? {
        if let da = currentMountInfoFromDADisk(bsdName: bsdName) {
            return da
        }
        guard !isSandboxed else { return nil }
        let res = runCommand("/usr/sbin/diskutil", arguments: ["info", "-plist", bsdName])
        guard res.status == 0,
              let data = res.output.data(using: .utf8),
              let info = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let mp = info["MountPoint"] as? String,
              !mp.isEmpty else {
            return nil
        }
        let fs = probeStatFS(atPath: mp)
        let ro = fs?.isReadOnly ?? (info["Writable"] as? Bool == false)
        return (mp, fs?.fstype ?? "ntfs", ro)
    }

    private nonisolated static func sanitizedMountFolderName(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "THLNTFS_Drive" : cleaned
    }

    private nonisolated static func candidateMountDirectories(folderName: String) -> [URL] {
        var dirs: [URL] = [URL(fileURLWithPath: "/Volumes/\(folderName)")]
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            dirs.append(appSupport.appendingPathComponent("THLNTFS/Mounts/\(folderName)"))
        }
        return dirs
    }

    nonisolated static func runCommand(_ executable: String, arguments: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (-1, error.localizedDescription)
        }
    }
}
