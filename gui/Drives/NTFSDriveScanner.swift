import Foundation
import AppKit

/// 2.0 面向 FSKit 沙箱架构的已识别存储卷模型
public struct Drive: Identifiable, Equatable, Sendable {
    public let identifier: String
    public let fsType: String
    public let label: String
    public let size: String
    public let mountPoint: String?
    public let isReadOnly: Bool
    public let totalBytes: Int64
    public let freeBytes: Int64

    public var id: String { identifier }
    public var isMounted: Bool { mountPoint != nil && !(mountPoint?.isEmpty ?? true) }

    public init(
        identifier: String,
        fsType: String,
        label: String,
        size: String,
        mountPoint: String? = nil,
        isReadOnly: Bool = false,
        totalBytes: Int64 = 0,
        freeBytes: Int64 = 0
    ) {
        self.identifier = identifier
        self.fsType = fsType
        self.label = label
        self.size = size
        self.mountPoint = mountPoint
        self.isReadOnly = isReadOnly
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
    }
}

/// 沙箱安全的外置 NTFS 卷扫描与操作控制器
@MainActor
public final class NTFSDriveScanner: ObservableObject {
    @Published public private(set) var drives: [Drive] = []
    @Published public private(set) var lastError: String?
    @Published public private(set) var isScanning: Bool = false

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
            Self.scanMountedExternalNTFSVolumes()
        }.value
        self.drives = scanned
    }

    public func unmount(drive: Drive) async -> Bool {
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

    /// 100% 沙箱合规的只读挂载卷枚举（利用 FileManager 标准卷资源键，无任何特权或越界进程调用）
    private nonisolated static func scanMountedExternalNTFSVolumes() -> [Drive] {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeIsReadOnlyKey,
            .volumeIsInternalKey,
            .volumeLocalizedFormatDescriptionKey,
            .volumeUUIDStringKey,
        ]
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) else {
            return []
        }

        var results: [Drive] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.volumeIsInternal == true { continue }

            let formatDesc = (values.volumeLocalizedFormatDescription ?? "").lowercased()
            guard formatDesc.contains("ntfs") || formatDesc.contains("windows nt") || formatDesc.contains("thlntfs") else {
                continue
            }

            let name = values.volumeName ?? url.lastPathComponent
            let total = Int64(values.volumeTotalCapacity ?? 0)
            let free = Int64(values.volumeAvailableCapacity ?? 0)
            let isReadOnly = values.volumeIsReadOnly ?? false
            let uuid = values.volumeUUIDString ?? url.path
            let formatted = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)

            results.append(Drive(
                identifier: uuid,
                fsType: "NTFS",
                label: name,
                size: formatted,
                mountPoint: url.path,
                isReadOnly: isReadOnly,
                totalBytes: total,
                freeBytes: free
            ))
        }
        return results
    }
}
