import AppKit

/// `NSWorkspace` 抽象协议，便于单元测试隔离。
public protocol WorkspaceOpening {
    @discardableResult
    func openPathInFinder(_ path: String) -> Bool
}

extension NSWorkspace: WorkspaceOpening {
    public func openPathInFinder(_ path: String) -> Bool {
        openPathInFinder(path, uuid: nil)
    }

    public func openPathInFinder(_ path: String, uuid: String? = nil) -> Bool {
        let url = URL(fileURLWithPath: path)

        for bookmarkKey in DiskOperationController.bookmarkLookupKeys(mountPoint: path, uuid: uuid) {
            if let bookmarkData = UserDefaults.standard.data(forKey: bookmarkKey) {
                var isStale = false
                if let scoped = try? URL(
                    resolvingBookmarkData: bookmarkData,
                    options: [.withSecurityScope],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                ), scoped.path == path {
                    let started = scoped.startAccessingSecurityScopedResource()
                    let opened = NSWorkspace.shared.open(scoped)
                    if started { scoped.stopAccessingSecurityScopedResource() }
                    if opened { return true }
                }
            }
        }

        if !SystemDiskScanner.isSandboxed {
            if NSWorkspace.shared.open(url) {
                return true
            }
            if NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path) {
                return true
            }
        }

        // 沙盒内未持有该卷 Security-Scoped Bookmark 时，仅安全调用 activateFileViewerSelecting，避免触发权限拒绝弹窗
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return true
    }
}

/// 在沙箱环境下通过原生 `NSWorkspace` 在访达中安全展示已挂载的 NTFS 卷。
@MainActor
public final class FinderOpener {
    private let workspace: any WorkspaceOpening

    public init(workspace: any WorkspaceOpening = NSWorkspace.shared) {
        self.workspace = workspace
    }

    public func isEnabled(for state: MountState) -> Bool {
        state == .mountedReadWrite || state == .mountedReadOnly || state == .mountedReadOnlyDirty
    }

    public func open(_ drive: Drive, state: MountState = .mountedReadWrite, mountPoint: String? = nil) {
        let targetPath = [mountPoint, drive.mountPoint]
            .compactMap { $0 }
            .first { !$0.isEmpty } ?? Self.mountPoint(for: drive)
        if let ws = workspace as? NSWorkspace {
            _ = ws.openPathInFinder(targetPath, uuid: drive.uuid.isEmpty ? nil : drive.uuid)
        } else {
            workspace.openPathInFinder(targetPath)
        }
    }

    static func mountPoint(for drive: Drive) -> String {
        let name = drive.label.isEmpty ? drive.identifier : drive.label
        return "/Volumes/\(name)"
    }
}
