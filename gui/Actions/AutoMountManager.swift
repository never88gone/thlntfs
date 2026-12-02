import Foundation
import SwiftUI

/// 监听新到达并已挂载的 NTFS 卷，发送系统通知并按用户设置自动在访达中打开（2.0 FSKit 自动挂载事件桥接）。
@MainActor
public final class AutoMountManager: ObservableObject {
    @Published public var isAutoMountEnabled: Bool = true
    private var handledDeviceIdentifiers: Set<String> = []

    public init(isAutoMountEnabled: Bool = true) {
        self.isAutoMountEnabled = isAutoMountEnabled
    }

    /// 当系统或 FSKit 自动挂载卷列表发生变化时，为新发现的已挂载卷触发提醒及自动打开访达。
    public func handleDiscoveredDrives(
        drives: [Drive],
        openFinderOnMount: Bool = false,
        finderOpener: FinderOpener? = nil,
        notificationManager: NotificationManager = .shared
    ) {
        guard isAutoMountEnabled else { return }

        for drive in drives where drive.isMounted {
            let identifier = drive.identifier
            if !handledDeviceIdentifiers.contains(identifier) {
                handledDeviceIdentifiers.insert(identifier)
                let label = drive.label.isEmpty ? identifier : drive.label
                notificationManager.postMountSuccess(
                    volumeLabel: label,
                    isReadOnly: drive.isReadOnly
                )
                if openFinderOnMount {
                    let state: MountState = drive.isReadOnly ? .mountedReadOnly : .mountedReadWrite
                    finderOpener?.open(drive, state: state, mountPoint: drive.mountPoint)
                }
            }
        }

        // 清理已弹出设备的历史标记，以便重新插入时再次响应
        let currentIdentifiers = Set(drives.filter(\.isMounted).map(\.identifier))
        handledDeviceIdentifiers = handledDeviceIdentifiers.intersection(currentIdentifiers)
    }
}
