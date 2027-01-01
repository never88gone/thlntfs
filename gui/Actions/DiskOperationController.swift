import Foundation
import AppKit
import SwiftUI

/// 负责处理沙盒安全磁盘管理、Security-Scoped 授权、卷标重命名与 Spotlight 索引配置的真实控制器
@MainActor
public final class DiskOperationController: ObservableObject {
    @Published public var isOperating: Bool = false
    @Published public var currentOperationName: String = ""
    @Published public var operationProgress: Double = 0.0
    @Published public var operationLogs: [String] = []
    @Published public var lastErrorMessage: String? = nil
    @Published public var isOperationSuccessful: Bool = false

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// 在系统原生「磁盘工具」中打开以进行底层的分区急救或格式化（符合 App Sandbox 规范）
    public func openSystemDiskUtility() {
        let appURL = URL(fileURLWithPath: "/System/Applications/Utilities/Disk Utility.app")
        NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
    }

    /// 真实重命名卷标（沙盒环境下先校验合法性并获取用户选定卷根目录授权，再通过 FSKit VFS 属性透传）
    public func renameVolume(partition: DiskPartition, newLabel: String, isChinese: Bool? = nil) async -> Bool {
        let label = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !partition.isInternal, AppConstants.validateDevice(partition.bsdName) else {
            lastErrorMessage = L10n.text(
                "不支持重命名内置磁盘或无效设备",
                en: "Renaming internal or invalid disks is not supported.",
                isChinese: isChinese
            )
            return false
        }
        if let validationError = DiskPartition.validateNTFSVolumeLabel(label, isChinese: isChinese) {
            lastErrorMessage = validationError
            return false
        }
        guard let mountPoint = partition.mountPoint, !mountPoint.isEmpty else {
            lastErrorMessage = L10n.text(
                "请先确保磁盘卷处于已挂载状态后再重命名",
                en: "Mount the volume before renaming it.",
                isChinese: isChinese
            )
            return false
        }

        isOperating = true
        lastErrorMessage = nil
        operationLogs = [L10n.tr("op_log_updating_label", partition.bsdName, label, isChinese: isChinese)]

        defer { isOperating = false }

        if SystemDiskScanner.isSandboxed {
            guard let scopedURL = resolveOrRequestDirectoryAccess(
                mountPoint: mountPoint,
                uuid: partition.uuid,
                promptMessage: L10n.text(
                    "请点击下方按钮授予“\(mountPoint)”目录的写入权限，以应用新卷标名称。",
                    en: "Grant access to \"\(mountPoint)\" so THLNTFS can update the volume label.",
                    isChinese: isChinese
                ),
                isChinese: isChinese
            ) else {
                lastErrorMessage = L10n.text(
                    "未获取目录写入权限，已取消重命名",
                    en: "Directory access was not granted; rename cancelled.",
                    isChinese: isChinese
                )
                isOperationSuccessful = false
                return false
            }

            let didStart = scopedURL.startAccessingSecurityScopedResource()
            defer {
                if didStart { scopedURL.stopAccessingSecurityScopedResource() }
            }

            do {
                var targetURL = scopedURL
                var rv = URLResourceValues()
                rv.volumeName = label
                try targetURL.setResourceValues(rv)
                isOperationSuccessful = true
                return true
            } catch {
                lastErrorMessage = error.localizedDescription
                isOperationSuccessful = false
                return false
            }
        }

        let bsd = partition.bsdName
        let res = await Task.detached(priority: .userInitiated) {
            SystemDiskScanner.runCommand("/usr/sbin/diskutil", arguments: ["rename", bsd, label])
        }.value

        let lines = res.output.split(whereSeparator: \.isNewline).map(String.init)
        operationLogs.append(contentsOf: lines)

        let ok = res.status == 0
        if !ok {
            let errText = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
            lastErrorMessage = errText.isEmpty ? "rename 退出码 \(res.status)" : errText
        }
        isOperationSuccessful = ok
        return ok
    }

    /// 真实写入或移除磁盘根目录 `.metadata_never_index`，沙盒下需先经过 `NSOpenPanel` 目录授权，失败如实返回 `false`
    public func toggleSpotlight(partition: DiskPartition, disable: Bool, isChinese: Bool? = nil) -> Bool {
        guard !partition.isInternal, let mountPoint = partition.mountPoint, !mountPoint.isEmpty else {
            lastErrorMessage = L10n.text(
                "磁盘未挂载，无法修改 Spotlight 索引状态",
                en: "Mount the volume before changing Spotlight indexing settings.",
                isChinese: isChinese
            )
            return false
        }

        lastErrorMessage = nil
        let targetDirURL: URL
        var didStartAccess = false

        if SystemDiskScanner.isSandboxed {
            guard let scoped = resolveOrRequestDirectoryAccess(
                mountPoint: mountPoint,
                uuid: partition.uuid,
                promptMessage: L10n.text(
                    "请授权访问“\(mountPoint)”以\(disable ? "创建" : "移除") .metadata_never_index 控制文件。",
                    en: "Grant access to \"\(mountPoint)\" to \(disable ? "create" : "remove") .metadata_never_index.",
                    isChinese: isChinese
                ),
                isChinese: isChinese
            ) else {
                lastErrorMessage = L10n.text(
                    "未授予卷根目录权限，Spotlight 设置未生效",
                    en: "Volume root access was not granted; Spotlight setting unchanged.",
                    isChinese: isChinese
                )
                return false
            }
            didStartAccess = scoped.startAccessingSecurityScopedResource()
            targetDirURL = scoped
        } else {
            targetDirURL = URL(fileURLWithPath: mountPoint)
        }

        defer {
            if didStartAccess { targetDirURL.stopAccessingSecurityScopedResource() }
        }

        let indexFile = targetDirURL.appendingPathComponent(".metadata_never_index")
        do {
            if disable {
                try Data().write(to: indexFile, options: .atomic)
            } else if FileManager.default.fileExists(atPath: indexFile.path) {
                try FileManager.default.removeItem(at: indexFile)
            }
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    /// 非沙盒模式下执行真实文件系统修复（`fsck_fskit`）
    public func verifyAndRepair(partition: DiskPartition) async -> Bool {
        guard !partition.isInternal, AppConstants.validateDevice(partition.bsdName) else {
            lastErrorMessage = "拒绝操作无效或内置系统分区: \(partition.bsdName)"
            return false
        }
        if SystemDiskScanner.isSandboxed {
            lastErrorMessage = L10n.text(
                "App Sandbox 模式下请使用系统「磁盘工具」执行急救验证与修复。",
                en: "Inside App Sandbox, please use Apple Disk Utility to run First Aid verification and repair."
            )
            openSystemDiskUtility()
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

        let lines = res.output.split(whereSeparator: \.isNewline).map(String.init)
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

    /// 非沙盒模式下执行真实抹掉并格式化（`newfs_fskit`）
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
        if SystemDiskScanner.isSandboxed {
            lastErrorMessage = L10n.text(
                "App Sandbox 模式下请使用系统「磁盘工具」执行抹掉与格式化。",
                en: "Inside App Sandbox, please use Apple Disk Utility to erase and format disks."
            )
            openSystemDiskUtility()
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

        let lines = res.output.split(whereSeparator: \.isNewline).map(String.init)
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

    public func reset() {
        isOperating = false
        currentOperationName = ""
        operationProgress = 0.0
        operationLogs = []
        lastErrorMessage = nil
        isOperationSuccessful = false
    }

    // MARK: - App Sandbox Security-Scoped Bookmark 管理（优先按卷 UUID 隔离，防止同名不同盘错配）

    nonisolated public static func primaryBookmarkKey(mountPoint: String, uuid: String?) -> String {
        let trimmedUUID = uuid?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedUUID.isEmpty {
            return "thlntfs.bookmark.uuid.\(trimmedUUID).\(mountPoint)"
        }
        return "thlntfs.bookmark.\(mountPoint)"
    }

    nonisolated public static func bookmarkLookupKeys(mountPoint: String, uuid: String?) -> [String] {
        let primary = primaryBookmarkKey(mountPoint: mountPoint, uuid: uuid)
        let legacy = "thlntfs.bookmark.\(mountPoint)"
        return primary == legacy ? [primary] : [primary, legacy]
    }

    private func resolveOrRequestDirectoryAccess(
        mountPoint: String,
        uuid: String?,
        promptMessage: String,
        isChinese: Bool? = nil
    ) -> URL? {
        let primaryKey = Self.primaryBookmarkKey(mountPoint: mountPoint, uuid: uuid)
        for key in Self.bookmarkLookupKeys(mountPoint: mountPoint, uuid: uuid) {
            if let bookmarkData = defaults.data(forKey: key) {
                var isStale = false
                if let resolved = try? URL(
                    resolvingBookmarkData: bookmarkData,
                    options: [.withSecurityScope],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                ), resolved.path == mountPoint {
                    if isStale || key != primaryKey,
                       let fresh = try? resolved.bookmarkData(options: [.withSecurityScope]) {
                        defaults.set(fresh, forKey: primaryKey)
                    }
                    return resolved
                }
            }
        }

        let panel = NSOpenPanel()
        panel.title = L10n.appName(isChinese: isChinese ?? L10n.isCurrentChinese)
        panel.message = promptMessage
        panel.prompt = L10n.text("授权访问", en: "Grant Access", isChinese: isChinese)
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = URL(fileURLWithPath: mountPoint)

        guard panel.runModal() == .OK, let selected = panel.url else {
            return nil
        }
        if let data = try? selected.bookmarkData(options: [.withSecurityScope]) {
            defaults.set(data, forKey: primaryKey)
        }
        return selected
    }
}
