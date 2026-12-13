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

/// 外置 NTFS 卷扫描与生命周期控制器（纯 IOKit/DiskArbitration 原生探测，无子进程伪造数据）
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

    /// 尝试读写挂载 NTFS 卷（非沙盒模式下可执行 mount -F；沙盒环境下如实引导弹窗推出重插）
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

    /// 安全弹出并卸载卷（在沙盒下直接使用原生 NSWorkspace.shared.unmountAndEjectDevice）
    public func unmount(drive: Drive) async -> Bool {
        if let mp = drive.mountPoint, !mp.isEmpty {
            let url = URL(fileURLWithPath: mp)
            do {
                try await NSWorkspace.shared.unmountAndEjectDevice(at: url)
                await refresh()
                lastError = nil
                return true
            } catch {
                if SystemDiskScanner.isSandboxed {
                    lastError = error.localizedDescription
                    return false
                }
            }
        }

        let targetBSD = AppConstants.validateDevice(drive.bsdName) ? drive.bsdName : drive.identifier
        if !SystemDiskScanner.isSandboxed && AppConstants.validateDevice(targetBSD) {
            let res = await Task.detached(priority: .userInitiated) {
                SystemDiskScanner.runCommand("/usr/sbin/diskutil", arguments: ["unmount", targetBSD])
            }.value
            if res.status == 0 {
                await refresh()
                lastError = nil
                return true
            }
            lastError = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return false
    }

    public func clearError() {
        lastError = nil
    }

    private nonisolated static func scanExternalNTFSVolumes() -> [Drive] {
        let partitions = SystemDiskScanner.performNativeScan()
        return partitions
            .filter { !$0.isInternal && $0.fileSystem.isNTFS }
            .map { part in
                Drive(
                    identifier: part.bsdName,
                    bsdName: part.bsdName,
                    fsType: "NTFS",
                    label: part.label,
                    size: part.formattedTotal,
                    mountPoint: part.mountPoint,
                    isReadOnly: part.isReadOnly,
                    isMountedBySystemReadOnly: part.mountedByAppleReadOnlyNTFS,
                    totalBytes: part.totalBytes,
                    freeBytes: part.freeBytes
                )
            }
    }
}
