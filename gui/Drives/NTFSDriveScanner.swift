import Foundation
import AppKit

/// 2.0 面向 FSKit 沙箱架构的已识别存储卷模型
public struct Drive: Identifiable, Equatable, Sendable {
    public let identifier: String
    public let bsdName: String
    public let fsType: String
    public let label: String
    public let size: String
    public let mountPoint: String?
    public let isReadOnly: Bool
    public let isMountedBySystemReadOnly: Bool
    public let totalBytes: Int64
    public let freeBytes: Int64

    public var id: String { identifier }
    public var isMounted: Bool { mountPoint != nil && !(mountPoint?.isEmpty ?? true) }

    public init(
        identifier: String,
        bsdName: String? = nil,
        fsType: String,
        label: String,
        size: String,
        mountPoint: String? = nil,
        isReadOnly: Bool = false,
        isMountedBySystemReadOnly: Bool = false,
        totalBytes: Int64 = 0,
        freeBytes: Int64 = 0
    ) {
        self.identifier = identifier
        self.bsdName = bsdName ?? identifier
        self.fsType = fsType
        self.label = label
        self.size = size
        self.mountPoint = mountPoint
        self.isReadOnly = isReadOnly
        self.isMountedBySystemReadOnly = isMountedBySystemReadOnly
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
    }
}

/// 外置 NTFS 卷扫描与读写挂载控制器
@MainActor
public final class NTFSDriveScanner: ObservableObject {
    @Published public private(set) var drives: [Drive] = []
    @Published public private(set) var lastError: String?
    @Published public private(set) var isScanning: Bool = false
    @Published public private(set) var isMounting: Bool = false

    private var pollTask: Task<Void, Never>?

    public init() {}

    deinit {
        pollTask?.cancel()
    }

    public func startPolling(interval: Duration = .seconds(3)) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    public func refresh() async {
        isScanning = true
        defer { isScanning = false }
        let scanned = await Task.detached(priority: .userInitiated) {
            Self.scanExternalNTFSVolumes()
        }.value
        self.drives = scanned
    }

    /// 卸载只读卷（若存在）并通过 THLNTFS FSKit 以读/写模式挂载
    public func mountReadWrite(drive: Drive) async -> Bool {
        isMounting = true
        lastError = nil
        defer { isMounting = false }

        let targetBSD = AppConstants.validateDevice(drive.bsdName) ? drive.bsdName : drive.identifier
        let outcome = await SystemDiskScanner.mountNTFSReadWrite(
            bsdName: targetBSD,
            preferredLabel: drive.label
        )
        await refresh()
        if !outcome.success {
            lastError = outcome.errorMessage ?? "无法以读写模式挂载 \(drive.label)"
            return false
        }
        if outcome.isReadOnly {
            lastError = outcome.errorMessage ?? "卷 \(drive.label) 仍处于只读状态"
            return false
        }
        return true
    }

    public func unmount(drive: Drive) async -> Bool {
        let targetBSD = AppConstants.validateDevice(drive.bsdName) ? drive.bsdName : drive.identifier
        if AppConstants.validateDevice(targetBSD) {
            let res = await Task.detached(priority: .userInitiated) {
                SystemDiskScanner.runCommand("/usr/sbin/diskutil", arguments: ["unmount", targetBSD])
            }.value
            if res.status == 0 {
                await refresh()
                lastError = nil
                return true
            }
        }

        guard let mp = drive.mountPoint else { return false }
        let url = URL(fileURLWithPath: mp)
        do {
            try await NSWorkspace.shared.unmountAndEjectDevice(at: url)
            await refresh()
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    public func clearError() {
        lastError = nil
    }

    /// 综合 diskutil 外部设备列表与已挂载卷 URL，识别所有外置 NTFS 分区（含未挂载与系统只读占位）
    private nonisolated static func scanExternalNTFSVolumes() -> [Drive] {
        var results: [Drive] = []
        var seenBSD = Set<String>()
        var seenMountPoints = Set<String>()

        // 1. 通过 diskutil 识别所有外置 NTFS 分区（含未挂载分区及正确 bsdName）
        let listRes = SystemDiskScanner.runCommand("/usr/sbin/diskutil", arguments: ["list", "-plist", "external"])
        if listRes.status == 0,
           let data = listRes.output.data(using: .utf8),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
           let allDisks = plist["AllDisksAndPartitions"] as? [[String: Any]] {
            for disk in allDisks {
                if let isOSInternal = disk["OSInternal"] as? Bool, isOSInternal { continue }
                let partitions = disk["Partitions"] as? [[String: Any]] ?? []
                for part in partitions {
                    guard let bsd = part["DeviceIdentifier"] as? String,
                          AppConstants.validateDevice(bsd),
                          !seenBSD.contains(bsd) else { continue }
                    let infoRes = SystemDiskScanner.runCommand("/usr/sbin/diskutil", arguments: ["info", "-plist", bsd])
                    guard infoRes.status == 0,
                          let infoData = infoRes.output.data(using: .utf8),
                          let info = try? PropertyListSerialization.propertyList(from: infoData, options: [], format: nil) as? [String: Any] else {
                        continue
                    }
                    let mp = info["MountPoint"] as? String
                    let mountPoint = (mp != nil && !mp!.isEmpty) ? mp : nil
                    let stat = mountPoint.flatMap { SystemDiskScanner.probeStatFS(atPath: $0) }
                    guard SystemDiskScanner.isNTFS(diskutilInfo: info, statfsType: stat?.fstype) else { continue }

                    let rawLabel = info["VolumeName"] as? String ?? ""
                    let label = rawLabel.isEmpty ? bsd : rawLabel
                    let total = info["TotalSize"] as? Int64 ?? (info["Size"] as? Int64 ?? 0)
                    let free = info["FreeSpace"] as? Int64 ?? 0
                    let isReadOnly = stat?.isReadOnly ?? (info["Writable"] as? Bool == false)
                    let isSysRO = (mountPoint != nil) && isReadOnly && (stat?.fstype == "ntfs" || stat?.fstype == nil)
                    let formatted = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)

                    seenBSD.insert(bsd)
                    if let mountPoint { seenMountPoints.insert(mountPoint) }
                    results.append(Drive(
                        identifier: bsd,
                        bsdName: bsd,
                        fsType: "NTFS",
                        label: label,
                        size: formatted,
                        mountPoint: mountPoint,
                        isReadOnly: isReadOnly,
                        isMountedBySystemReadOnly: isSysRO,
                        totalBytes: total,
                        freeBytes: free
                    ))
                }
            }
        }

        // 2. 补充扫描 mountedVolumeURLs 中挂在自定义路径（如 Application Support/THLNTFS/Mounts）的卷
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeIsReadOnlyKey,
            .volumeIsInternalKey,
            .volumeLocalizedFormatDescriptionKey,
            .volumeUUIDStringKey,
        ]
        if let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) {
            for url in urls where !seenMountPoints.contains(url.path) {
                guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                if values.volumeIsInternal == true { continue }

                let stat = SystemDiskScanner.probeStatFS(atPath: url.path)
                let formatDesc = (values.volumeLocalizedFormatDescription ?? "").lowercased()
                let isNTFS = formatDesc.contains("ntfs") || formatDesc.contains("windows nt") || formatDesc.contains("thlntfs") || (stat?.fstype.contains("thlntfs") ?? false)
                guard isNTFS else { continue }

                let bsd = stat?.bsdName ?? (values.volumeUUIDString ?? url.path)
                if seenBSD.contains(bsd) { continue }
                let name = values.volumeName ?? url.lastPathComponent
                let total = Int64(values.volumeTotalCapacity ?? 0)
                let free = Int64(values.volumeAvailableCapacity ?? 0)
                let isReadOnly = stat?.isReadOnly ?? (values.volumeIsReadOnly ?? false)
                let isSysRO = isReadOnly && (stat?.fstype == "ntfs")
                let formatted = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)

                seenBSD.insert(bsd)
                seenMountPoints.insert(url.path)
                results.append(Drive(
                    identifier: bsd,
                    bsdName: bsd,
                    fsType: "NTFS",
                    label: name,
                    size: formatted,
                    mountPoint: url.path,
                    isReadOnly: isReadOnly,
                    isMountedBySystemReadOnly: isSysRO,
                    totalBytes: total,
                    freeBytes: free
                ))
            }
        }
        return results
    }
}
