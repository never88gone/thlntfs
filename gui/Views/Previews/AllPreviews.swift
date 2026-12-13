import SwiftUI

#if DEBUG
private extension DiskPartition {
    static let previewNTFS = DiskPartition(
        bsdName: "disk76s1",
        label: "Win10",
        fileSystem: .ntfs,
        totalBytes: 31_271_682_048,
        freeBytes: 30_000_000_000,
        mountPoint: "/Volumes/Win10",
        isMounted: true,
        isReadOnly: false,
        isDirty: false,
        busProtocol: .usb,
        uuid: "54484C4E-5446-4000-857A-044903FABC1A",
        isInternal: false,
        partitionScheme: "MBR (FDisk)"
    )
}

#Preview("Card Style") {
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

#Preview("MainWindow - 主管理窗口") {
    MainWindowView(
        appState: AppState(),
        driveScanner: NTFSDriveScanner(),
        extensionManager: FSKitExtensionManager(),
        diskOpController: DiskOperationController(),
        settings: Settings()
    )
}

#Preview("MainWindow - 分区详情看板") {
    VolumeDetailView(
        partition: .constant(.previewNTFS),
        diskOpController: DiskOperationController()
    )
    .frame(width: 680, height: 850)
}
#endif
