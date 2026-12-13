import Foundation
import SwiftUI

/// 负责处理高级磁盘维护操作（格式化、文件系统一致性修复、卷标修改与卷属性）的控制器
@MainActor
public final class DiskOperationController: ObservableObject {
    @Published public var isOperating: Bool = false
    @Published public var currentOperationName: String = ""
    @Published public var operationProgress: Double = 0.0
    @Published public var operationLogs: [String] = []
    @Published public var lastErrorMessage: String? = nil
    @Published public var isOperationSuccessful: Bool = false

    public init() {}

    /// 执行真实的文件系统验证与修复（经由 FSKit fsck_fskit -t thlntfs 执行一致性修复与脏日志清理）
    public func verifyAndRepair(partition: DiskPartition) async -> Bool {
        guard !partition.isInternal, AppConstants.validateDevice(partition.bsdName) else {
            lastErrorMessage = "拒绝操作无效或内置系统分区: \(partition.bsdName)"
            return false
        }

        isOperating = true
        currentOperationName = L10n.tr("op_verifying_and_repairing", partition.label)
        operationProgress = 0.15
        operationLogs = [L10n.tr("op_log_start_fsck", partition.bsdName)]
        lastErrorMessage = nil
        isOperationSuccessful = false

        let bsd = partition.bsdName
        let wasMounted = partition.isMounted
        if partition.fileSystem.isNTFS {
            if wasMounted {
                operationLogs.append("$ /usr/sbin/diskutil unmount \(bsd)")
                _ = await Task.detached(priority: .userInitiated) {
                    SystemDiskScanner.runCommand("/usr/sbin/diskutil", arguments: ["unmount", bsd])
                }.value
            }
            operationLogs.append("$ /sbin/fsck_fskit -t thlntfs -y /dev/\(bsd)")
            operationProgress = 0.45

            let res = await Task.detached(priority: .userInitiated) {
                SystemDiskScanner.runCommand("/sbin/fsck_fskit", arguments: ["-t", "thlntfs", "-y", "/dev/\(bsd)"])
            }.value

            operationLogs.append(contentsOf: res.output.split(whereSeparator: \.isNewline).map(String.init))
            if wasMounted {
                _ = await SystemDiskScanner.mountNTFSReadWrite(bsdName: bsd, preferredLabel: partition.label)
            }
            operationProgress = 1.0
            if res.status == 0 {
                operationLogs.append(L10n.tr("op_log_fs_healthy"))
                isOperationSuccessful = true
            } else {
                let errText = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
                lastErrorMessage = errText.isEmpty ? "fsck_fskit 退出码 \(res.status)" : errText
                isOperationSuccessful = false
            }
            isOperating = false
            return isOperationSuccessful
        }

        operationLogs.append("$ /usr/sbin/diskutil repairVolume \(bsd)")
        operationProgress = 0.45

        let res = await Task.detached(priority: .userInitiated) {
            SystemDiskScanner.runCommand("/usr/sbin/diskutil", arguments: ["repairVolume", bsd])
        }.value

        let lines = res.output
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        operationLogs.append(contentsOf: lines)
        operationProgress = 1.0

        if res.status == 0 {
            operationLogs.append(L10n.tr("op_log_fs_healthy"))
            isOperationSuccessful = true
        } else {
            let errText = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
            lastErrorMessage = errText.isEmpty ? "repairVolume 退出码 \(res.status)" : errText
            isOperationSuccessful = false
        }
        isOperating = false
        return isOperationSuccessful
    }

    /// 执行真实抹掉并格式化为目标文件系统（NTFS 使用原生 FSKit newfs_fskit -t thlntfs）
    public func eraseAsNTFS(
        partition: DiskPartition,
        newLabel: String,
        clusterSize: Int = 4096,
        quickFormat: Bool = true,
        targetFileSystem: DiskPartition.FileSystemType = .ntfs
    ) async -> Bool {
        guard !partition.isInternal, AppConstants.validateDevice(partition.bsdName) else {
            lastErrorMessage = "拒绝抹掉无效或内置系统分区: \(partition.bsdName)"
            return false
        }

        isOperating = true
        currentOperationName = L10n.tr("op_erasing_and_formatting", partition.bsdName)
        operationProgress = 0.1
        operationLogs = [L10n.tr("op_log_prepare_erase", partition.bsdName)]
        lastErrorMessage = nil
        isOperationSuccessful = false

        let rawLabel = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalLabel = rawLabel.isEmpty ? "Untitled_NTFS" : rawLabel
        let bsd = partition.bsdName

        if targetFileSystem == .ntfs {
            operationLogs.append("$ /usr/sbin/diskutil unmount \(bsd)")
            operationProgress = 0.25
            _ = await Task.detached(priority: .userInitiated) {
                SystemDiskScanner.runCommand("/usr/sbin/diskutil", arguments: ["unmount", bsd])
            }.value

            operationLogs.append("$ /sbin/newfs_fskit -t thlntfs -v \(finalLabel) -c \(clusterSize) /dev/\(bsd)")
            operationProgress = 0.55

            let res = await Task.detached(priority: .userInitiated) {
                SystemDiskScanner.runCommand(
                    "/sbin/newfs_fskit",
                    arguments: ["-t", "thlntfs", "-v", finalLabel, "-c", "\(clusterSize)", "/dev/\(bsd)"]
                )
            }.value

            operationLogs.append(contentsOf: res.output.split(whereSeparator: \.isNewline).map(String.init))
            if res.status == 0 {
                operationProgress = 0.85
                _ = await SystemDiskScanner.mountNTFSReadWrite(bsdName: bsd, preferredLabel: finalLabel)
                operationProgress = 1.0
                operationLogs.append(L10n.tr("op_log_format_success"))
                isOperationSuccessful = true
            } else {
                operationProgress = 1.0
                let errText = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
                lastErrorMessage = errText.isEmpty ? "newfs_fskit 退出码 \(res.status)" : errText
                isOperationSuccessful = false
            }
            isOperating = false
            return isOperationSuccessful
        }

        let fsFormat: String = switch targetFileSystem {
        case .exfat: "ExFAT"
        case .fat32: "MS-DOS FAT32"
        default: "ExFAT"
        }

        operationLogs.append("$ /usr/sbin/diskutil eraseVolume \(fsFormat) \(finalLabel) \(bsd)")
        operationProgress = 0.45

        let res = await Task.detached(priority: .userInitiated) {
            SystemDiskScanner.runCommand(
                "/usr/sbin/diskutil",
                arguments: ["eraseVolume", fsFormat, finalLabel, bsd]
            )
        }.value

        let lines = res.output
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        operationLogs.append(contentsOf: lines)
        operationProgress = 1.0

        if res.status == 0 {
            operationLogs.append(L10n.tr("op_log_format_success"))
            isOperationSuccessful = true
        } else {
            let errText = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
            lastErrorMessage = errText.isEmpty ? "eraseVolume 退出码 \(res.status)" : errText
            isOperationSuccessful = false
        }
        isOperating = false
        return isOperationSuccessful
    }

    /// 真实重命名卷标（若经由 THLNTFS 挂载，将透传至 Rust set_volume_label_io）
    public func renameVolume(partition: DiskPartition, newLabel: String) async -> Bool {
        let label = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, !partition.isInternal, AppConstants.validateDevice(partition.bsdName) else {
            return false
        }
        isOperating = true
        lastErrorMessage = nil
        operationLogs = [L10n.tr("op_log_updating_label", partition.bsdName, label)]

        let bsd = partition.bsdName
        let res = await Task.detached(priority: .userInitiated) {
            SystemDiskScanner.runCommand("/usr/sbin/diskutil", arguments: ["rename", bsd, label])
        }.value

        let lines = res.output
            .split(whereSeparator: \.isNewline)
            .map(String.init)
        operationLogs.append(contentsOf: lines)

        let ok = res.status == 0
        if !ok {
            let errText = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
            lastErrorMessage = errText.isEmpty ? "rename 退出码 \(res.status)" : errText
        }
        isOperationSuccessful = ok
        isOperating = false
        return ok
    }

    /// 设置 Spotlight 禁用标记
    public func toggleSpotlight(partition: DiskPartition, disable: Bool) {
        guard let mountPoint = partition.mountPoint, !mountPoint.isEmpty else { return }
        let indexFile = URL(fileURLWithPath: mountPoint).appendingPathComponent(".metadata_never_index")
        if disable {
            try? "".write(to: indexFile, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: indexFile)
        }
    }

    public func reset() {
        isOperating = false
        currentOperationName = ""
        operationProgress = 0.0
        operationLogs = []
        lastErrorMessage = nil
        isOperationSuccessful = false
    }
}
