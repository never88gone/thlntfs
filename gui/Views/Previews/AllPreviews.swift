import SwiftUI

// MARK: - 全局集中 SwiftUI 视图预览 (All Previews)

#Preview("Card Style - 卡片微高光样式") {
    VStack(spacing: 16) {
        Text("卡片样式预览").font(.headline)
        Text("双层微描边、顶部微高光与毛玻璃底色").foregroundColor(.secondary)
    }
    .frame(width: 340, height: 180)
    .ntfsCardStyle()
    .padding()
}

#Preview("Onboarding - FSKit 扩展引导") {
    FSKitSetupView(
        extensionManager: FSKitExtensionManager(),
        settings: Settings(),
        onOpenMainWindow: {},
        onQuit: {}
    )
}

#Preview("Preferences - 偏好设置主窗口") {
    MainPreferencesWindowView(
        settings: Settings(),
        extensionManager: FSKitExtensionManager()
    )
}

#Preview("Preferences - 常规设置选项卡") {
    GeneralSettingsTab(settings: Settings())
        .frame(width: 580, height: 480)
}

#Preview("Preferences - 驱动与性能选项卡") {
    DriverPerformanceTab(settings: Settings())
        .frame(width: 580, height: 480)
}

#Preview("Preferences - FSKit 系统扩展状态") {
    ExtensionStatusTab(
        extensionManager: FSKitExtensionManager(),
        settings: Settings()
    )
    .frame(width: 580, height: 480)
}

#Preview("Preferences - 系统自检与关于") {
    DiagnosticsAboutTab(extensionManager: FSKitExtensionManager())
        .frame(width: 580, height: 480)
}

#Preview("Sheet - 抹掉并格式化分区") {
    EraseVolumeSheet(
        partition: .mockNTFS,
        diskOpController: DiskOperationController(),
        onDismiss: {}
    )
}

#Preview("Sheet - 卷标重命名") {
    RenameVolumeSheet(
        partition: .mockNTFS,
        diskOpController: DiskOperationController(),
        onRenameConfirmed: { _ in },
        onDismiss: {}
    )
}

#Preview("Sheet - 设为系统启动盘") {
    StartupDiskSheet(
        partition: .mockNTFS,
        startupManager: StartupDiskManager(),
        onDismiss: {}
    )
}

#Preview("Sheet - 急救与修复") {
    VerifyRepairSheet(
        partition: .mockDirtyNTFS,
        diskOpController: DiskOperationController(),
        onDismiss: {}
    )
}

#Preview("MainWindow - 主管理窗口总览") {
    MainWindowView(
        appState: AppState(),
        driveScanner: NTFSDriveScanner(),
        extensionManager: FSKitExtensionManager(),
        diskOpController: DiskOperationController(),
        startupManager: StartupDiskManager(),
        settings: Settings()
    )
}

#Preview("MainWindow - 侧边栏列表") {
    SidebarView(
        selectedPartitionId: .constant(DiskPartition.mockNTFS.id),
        partitions: [.mockNTFS, .mockDirtyNTFS, .mockExFAT, .mockInternalAPFS]
    )
    .frame(width: 270, height: 520)
}

#Preview("MainWindow - 分区详情大看板") {
    VolumeDetailView(
        partition: .constant(.mockDirtyNTFS),
        diskOpController: DiskOperationController(),
        startupManager: StartupDiskManager()
    )
    .frame(width: 680, height: 850)
}
