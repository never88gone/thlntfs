import Foundation

/// 负责探测宿主 macOS 真实外置物理磁盘与内置核心磁盘的扫描器
@MainActor
public final class SystemDiskScanner: ObservableObject {
    @Published public private(set) var physicalPartitions: [DiskPartition] = []
    @Published public private(set) var isScanning: Bool = false
    @Published public private(set) var lastScanError: String?

    public init() {}

    /// 执行全量物理磁盘扫描
    public func scan() async -> [DiskPartition] {
        isScanning = true
        lastScanError = nil

        let partitions = await Task.detached(priority: .userInitiated) {
            Self.performDiskutilScan()
        }.value

        self.physicalPartitions = partitions
        self.isScanning = false
        return partitions
    }

    /// 安全卸载外置磁盘卷 (严格限制在合法设备上，禁止操作系统关键卷)
    public func unmount(partition: DiskPartition) async -> Bool {
        guard !partition.isInternal else { return false }
        guard AppConstants.validateDevice(partition.bsdName) else { return false }

        return await Task.detached(priority: .userInitiated) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
            p.arguments = ["unmount", partition.bsdName]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            do {
                try p.run()
                p.waitUntilExit()
                return p.terminationStatus == 0
            } catch {
                return false
            }
        }.value
    }

    /// 安全挂载外置磁盘卷（NTFS 自动优先卸载系统只读挂载并路由到 THLNTFS FSKit 读写挂载）
    public func mount(partition: DiskPartition) async -> Bool {
        guard !partition.isInternal else { return false }
        guard AppConstants.validateDevice(partition.bsdName) else { return false }

        if partition.fileSystem.isNTFS {
            let outcome = await Self.mountNTFSReadWrite(bsdName: partition.bsdName, preferredLabel: partition.label)
            lastScanError = outcome.success ? nil : outcome.errorMessage
            return outcome.success && !outcome.isReadOnly
        }

        return await Task.detached(priority: .userInitiated) {
            let res = Self.runCommand("/usr/sbin/diskutil", arguments: ["mount", partition.bsdName])
            return res.status == 0
        }.value
    }

    /// 将 NTFS 分区卸载（如已系统只读挂载）并以 THLNTFS FSKit 读/写模式重新挂载
    public nonisolated static func mountNTFSReadWrite(
        bsdName: String,
        preferredLabel: String
    ) async -> (success: Bool, mountPoint: String?, isReadOnly: Bool, errorMessage: String?) {
        guard AppConstants.validateDevice(bsdName) else {
            return (false, nil, true, "无效的磁盘设备标识: \(bsdName)")
        }
        return await Task.detached(priority: .userInitiated) {
            // 1. 如当前已挂载（例如被系统自带 ntfs.fs 占为只读），先安全卸载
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

            // 2. 先尝试 diskutil mount（当 FSProbeOrder 生效且系统已启用 THLNTFSFileSystem 时直接走原生挂载）
            let diskutilMount = runCommand("/usr/sbin/diskutil", arguments: ["mount", bsdName])
            if diskutilMount.status == 0, let mounted = currentMountInfo(forBSDName: bsdName) {
                if !mounted.isReadOnly {
                    return (true, mounted.mountPoint, false, nil)
                }
                // 苹果系统 ntfs.fs 抢占了自动挂载 -> 立即卸载并改走显式 mount -F -t thlntfs
                _ = runCommand("/usr/sbin/diskutil", arguments: ["unmount", bsdName])
            }

            // 3. 显式调用 FSKit (-F -t thlntfs) 强制使用 THLNTFSFileSystem 读写挂载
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

            let hint: String
            if lastMountError.localizedCaseInsensitiveContains("disabled") {
                hint = "请前往「系统设置 -> 通用 -> 登录项与扩展 -> 文件系统扩展」启用 THLNTFSFileSystem。"
            } else {
                hint = "可在终端执行：diskutil unmount /dev/\(bsdName) && mkdir -p ~/Volumes/\(safeName) && mount -F -t thlntfs /dev/\(bsdName) ~/Volumes/\(safeName)"
            }
            let detail = lastMountError.isEmpty ? "mount -F -t thlntfs 执行失败" : lastMountError
            return (false, nil, true, "\(detail)\n\(hint)")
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

    public nonisolated static func probeStatFS(atPath path: String) -> (fstype: String, isReadOnly: Bool, bsdName: String?)? {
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
        return (fstype.lowercased(), isRO, bsd)
    }

    private nonisolated static func currentMountInfo(forBSDName bsdName: String) -> (mountPoint: String, fstype: String, isReadOnly: Bool)? {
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

    // MARK: - 私有底层扫描实现

    private nonisolated static func performDiskutilScan() -> [DiskPartition] {
        var result: [DiskPartition] = []

        // 1. 扫描物理外置磁盘
        let externalIdents = fetchExternalPhysicalIdentifiers()
        for ident in externalIdents {
            if let partition = probePartition(identifier: ident, isInternal: false) {
                result.append(partition)
            }
        }

        // 2. 扫描系统内置主磁盘
        if let internalPartition = probeInternalMainDisk() {
            result.append(internalPartition)
        }

        return result
    }

    /// 获取所有外置分区标识符 (支持外置 NTFS 物理盘与 NTFS 测试磁盘镜像，过滤系统模拟器/软件 DMG)
    private nonisolated static func fetchExternalPhysicalIdentifiers() -> [String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        p.arguments = ["list", "-plist", "external"]
        let pipe = Pipe()
        p.standardOutput = pipe
        do {
            try p.run()
        } catch {
            return []
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()

        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let allDisks = plist["AllDisksAndPartitions"] as? [[String: Any]] else {
            return []
        }

        var identifiers: [String] = []
        for disk in allDisks {
            if let isOSInternal = disk["OSInternal"] as? Bool, isOSInternal {
                continue
            }

            let partitions = disk["Partitions"] as? [[String: Any]] ?? []
            for part in partitions {
                guard let ident = part["DeviceIdentifier"] as? String else { continue }
                let mp = part["MountPoint"] as? String ?? ""
                if mp.contains("CoreSimulator") || mp.contains("cryptex") { continue }
                if AppConstants.validateDevice(ident) {
                    identifiers.append(ident)
                }
            }

            let apfsVols = disk["APFSVolumes"] as? [[String: Any]] ?? []
            for vol in apfsVols {
                guard let ident = vol["DeviceIdentifier"] as? String else { continue }
                let mp = vol["MountPoint"] as? String ?? ""
                if mp.contains("CoreSimulator") { continue }
                if AppConstants.validateDevice(ident) {
                    identifiers.append(ident)
                }
            }
        }
        return identifiers
    }

    /// 探测特定分区的详细硬件与文件系统属性
    private nonisolated static func probePartition(identifier: String, isInternal: Bool) -> DiskPartition? {
        guard AppConstants.validateDevice(identifier) else { return nil }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        p.arguments = ["info", "-plist", identifier]
        let pipe = Pipe()
        p.standardOutput = pipe
        do {
            try p.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()

        guard let info = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }

        let busProtocolStr = info["BusProtocol"] as? String ?? "USB"
        let rawLabel = info["VolumeName"] as? String ?? ""
        let label = rawLabel.isEmpty ? identifier : rawLabel
        let fsName = info["FilesystemName"] as? String ?? (info["FilesystemType"] as? String ?? "")
        let mountPoint = info["MountPoint"] as? String
        let isMounted = (mountPoint != nil && !mountPoint!.isEmpty)
        let statfsInfo = isMounted ? mountPoint.flatMap { probeStatFS(atPath: $0) } : nil
        let isNTFS = Self.isNTFS(diskutilInfo: info, statfsType: statfsInfo?.fstype)

        // 非 NTFS 的虚拟镜像（如软件安装包 DMG、Xcode 模拟器镜像）依然过滤，仅放行真实外置盘及 NTFS 镜像
        if !isNTFS && (busProtocolStr.localizedCaseInsensitiveContains("Disk Image") ||
                       busProtocolStr.localizedCaseInsensitiveContains("Virtual")) {
            return nil
        }

        let total = info["TotalSize"] as? Int64 ?? (info["Size"] as? Int64 ?? 0)
        let free = info["FreeSpace"] as? Int64 ?? 0
        let uuid = info["VolumeUUID"] as? String ?? UUID().uuidString
        let isReadOnly = statfsInfo?.isReadOnly ?? (info["Writable"] as? Bool == false)

        let fileSystem: DiskPartition.FileSystemType
        let lowerFs = fsName.lowercased()
        if isNTFS {
            fileSystem = .ntfs
        } else if lowerFs.contains("fat32") || lowerFs.contains("msdos") || lowerFs.contains("fat") {
            fileSystem = .fat32
        } else if lowerFs.contains("exfat") {
            fileSystem = .exfat
        } else if lowerFs.contains("apfs") {
            fileSystem = .apfs
        } else if lowerFs.contains("hfs") {
            fileSystem = .hfsPlus
        } else if lowerFs.contains("ext4") {
            fileSystem = .ext4
        } else {
            fileSystem = .unknown
        }

        let busProtocol: DiskPartition.BusProtocol
        let lowerBus = busProtocolStr.lowercased()
        if lowerBus.contains("usb") {
            busProtocol = .usb
        } else if lowerBus.contains("thunderbolt") {
            busProtocol = .thunderbolt
        } else if lowerBus.contains("pci") {
            busProtocol = .pcie
        } else if lowerBus.contains("nvme") {
            busProtocol = .nvme
        } else if lowerBus.contains("disk image") || lowerBus.contains("virtual") {
            busProtocol = .virtual
        } else {
            busProtocol = .usb
        }

        return DiskPartition(
            id: identifier,
            bsdName: identifier,
            label: label,
            fileSystem: fileSystem,
            totalBytes: total,
            freeBytes: free,
            mountPoint: isMounted ? mountPoint : nil,
            isMounted: isMounted,
            isReadOnly: isReadOnly,
            isDirty: isNTFS && isReadOnly && statfsInfo?.fstype != "ntfs",
            busProtocol: busProtocol,
            uuid: uuid,
            isInternal: isInternal
        )
    }

    /// 探测系统内置主分区
    private nonisolated static func probeInternalMainDisk() -> DiskPartition? {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeUUIDStringKey
        ]
        let rootURL = URL(fileURLWithPath: "/")
        guard let values = try? rootURL.resourceValues(forKeys: Set(keys)) else {
            return nil
        }

        let name = values.volumeName ?? "Macintosh HD"
        let total = Int64(values.volumeTotalCapacity ?? 2_000_000_000_000)
        let free = Int64(values.volumeAvailableCapacity ?? 800_000_000_000)
        let uuid = values.volumeUUIDString ?? "INTERNAL-SYSTEM-ROOT"

        return DiskPartition(
            id: "system_internal_disk",
            bsdName: "disk0s2",
            label: name,
            fileSystem: .apfs,
            totalBytes: total,
            freeBytes: free,
            mountPoint: "/",
            isMounted: true,
            isReadOnly: false,
            isDirty: false,
            busProtocol: .pcie,
            uuid: uuid,
            isInternal: true
        )
    }
}
