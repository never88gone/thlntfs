import Foundation
import SwiftUI

/// 监听新到达并已挂载的 NTFS 卷，按用户开关真实控制通知提醒与自动打开访达。
@MainActor
public final class AutoMountManager: ObservableObject {
    @Published public var isAutoMountEnabled: Bool = true
    private var handledDeviceIdentifiers: Set<String> = []
    private var hasEstablishedBaseline: Bool = false

    public init(isAutoMountEnabled: Bool = true) {
        self.isAutoMountEnabled = isAutoMountEnabled
    }

    public func handleDiscoveredDrives(
        drives: [Drive],
        openFinderOnMount: Bool = false,
        notificationsEnabled: Bool = true,
        isChinese: Bool? = nil,
        finderOpener: FinderOpener? = nil,
        notificationManager: NotificationManager = .shared
    ) {
        let currentIdentifiers = Set(drives.filter(\.isMounted).map(\.identifier))

        // 应用启动首轮扫描仅建立已存在挂载盘基准，避免每次启动 App 自动弹窗打扰用户
        if !hasEstablishedBaseline {
            hasEstablishedBaseline = true
            handledDeviceIdentifiers = currentIdentifiers
            return
        }

        guard isAutoMountEnabled else {
            handledDeviceIdentifiers = currentIdentifiers
            return
        }

        for drive in drives where drive.isMounted {
            let identifier = drive.identifier
            if !handledDeviceIdentifiers.contains(identifier) {
                handledDeviceIdentifiers.insert(identifier)
                let label = drive.label.isEmpty ? identifier : drive.label
                if notificationsEnabled {
                    notificationManager.postMountSuccess(
                        volumeLabel: label,
                        isReadOnly: drive.isReadOnly,
                        isChinese: isChinese
                    )
                }
                if openFinderOnMount {
                    let state: MountState = drive.isReadOnly ? .mountedReadOnly : .mountedReadWrite
                    finderOpener?.open(drive, state: state, mountPoint: drive.mountPoint)
                }
            }
        }

        handledDeviceIdentifiers = handledDeviceIdentifiers.intersection(currentIdentifiers)
    }
}
