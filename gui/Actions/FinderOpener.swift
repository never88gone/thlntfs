import AppKit

/// `NSWorkspace` 抽象协议，便于单元测试隔离。
public protocol WorkspaceOpening {
    @discardableResult
    func openPathInFinder(_ path: String) -> Bool
}

extension NSWorkspace: WorkspaceOpening {
    public func openPathInFinder(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        if NSWorkspace.shared.open(url) {
            return true
        }
        if NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path) {
            return true
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return true
    }
}

/// 在沙箱环境下通过原生 `NSWorkspace` 在访达中打开已挂载的 NTFS 卷。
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
        workspace.openPathInFinder(targetPath)
    }

    static func mountPoint(for drive: Drive) -> String {
        let name = drive.label.isEmpty ? drive.identifier : drive.label
        return "/Volumes/\(name)"
    }
}
