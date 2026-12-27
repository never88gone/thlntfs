import SwiftUI
import AppKit

/// 菜单栏弹出卡片主视图（纯 App Sandbox + FSKit 真实操作架构）。
public struct PopoverContentView: View {
    @ObservedObject public var appState: AppState
    @ObservedObject public var driveScanner: NTFSDriveScanner
    @ObservedObject public var extensionManager: FSKitExtensionManager
    @ObservedObject public var settings: Settings
    public let finderOpener: FinderOpener
    public let onOpenSettings: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openSettings) private var openSettings

    @MainActor
    public init(
        appState: AppState,
        driveScanner: NTFSDriveScanner,
        extensionManager: FSKitExtensionManager,
        settings: Settings,
        finderOpener: FinderOpener? = nil,
        onOpenSettings: @escaping () -> Void = {
            NotificationCenter.default.post(name: .thlntfsOpenSettings, object: nil)
        }
    ) {
        self.appState = appState
        self.driveScanner = driveScanner
        self.extensionManager = extensionManager
        self.settings = settings
        self.finderOpener = finderOpener ?? FinderOpener()
        self.onOpenSettings = onOpenSettings
    }

    public var body: some View {
        Group {
            if shouldShowExtensionSetup {
                FSKitSetupView(
                    extensionManager: extensionManager,
                    settings: settings,
                    onOpenMainWindow: openMainWindow,
                    onQuit: quit
                )
            } else {
                mainContent
            }
        }
        .task {
            await refreshAll()
        }
        .onChange(of: driveScanner.drives) { drives in
            syncAppState(for: drives)
        }
    }

    private var shouldShowExtensionSetup: Bool {
        switch extensionManager.state {
        case .disabled, .notInstalled, .error:
            return true
        case .checking, .enabled:
            return false
        }
    }

    private var mainContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            PopoverHeaderView(
                appState: appState,
                driveScanner: driveScanner,
                settings: settings,
                onOpenMainWindow: openMainWindow
            )

            extensionStatusBanner

            Divider()

            if driveScanner.drives.isEmpty {
                PopoverEmptyStateView(onRefresh: {
                    Task { await refreshAll() }
                })
            } else {
                DriveListView(
                    drives: driveScanner.drives,
                    isChineseOverride: settings.isChinese,
                    onMount: { drive in
                        Task {
                            await extensionManager.refreshStatus()
                            if !extensionManager.isReady {
                                extensionManager.openSystemExtensionSettings()
                                return
                            }
                            if SystemDiskScanner.isSandboxed {
                                let appURL = URL(fileURLWithPath: "/System/Applications/Utilities/Disk Utility.app")
                                _ = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
                                return
                            }
                            _ = await driveScanner.mountReadWrite(drive: drive)
                            syncAppState(for: driveScanner.drives)
                        }
                    },
                    onUnmount: { drive in
                        Task {
                            _ = await driveScanner.unmount(drive: drive)
                            syncAppState(for: driveScanner.drives)
                        }
                    },
                    onOpenFinder: { drive in
                        let state: MountState = drive.isReadOnly ? .mountedReadOnly : .mountedReadWrite
                        finderOpener.open(drive, state: state, mountPoint: drive.mountPoint)
                    }
                )
            }

            if driveScanner.isMounting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(settings.isChinese ? "正在以读/写模式挂载…" : "Mounting read/write…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let errorMessage = driveScanner.lastError {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(Color.ntfsRed)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            Divider()

            PopoverFooterView(
                extensionManager: extensionManager,
                settings: settings,
                onOpenSettings: {
                    PreferencesRouter.shared.registerOpenHandler { openSettings() }
                    PreferencesRouter.shared.open(tab: .general)
                },
                onOpenAbout: {
                    PreferencesRouter.shared.registerOpenHandler { openSettings() }
                    PreferencesRouter.shared.open(tab: .diagnosticsAbout)
                },
                onOpenMainWindow: openMainWindow,
                onRefresh: {
                    Task { await refreshAll() }
                },
                onQuit: quit
            )
            .onAppear {
                PreferencesRouter.shared.registerOpenHandler { openSettings() }
            }
        }
        .padding(12)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var extensionStatusBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: extensionManager.isReady ? "checkmark.shield.fill" : "clock.arrow.circlepath")
                .font(.system(size: 11))
                .foregroundColor(extensionManager.isReady ? Color.ntfsGreen : Color.ntfsBlue)
            Text(
                extensionManager.isReady
                ? (settings.isChinese ? "THLNTFS 读写驱动已就绪" : "THLNTFS Read/Write Driver Ready")
                : (settings.isChinese ? "正在检测 FSKit 文件系统扩展状态…" : "Checking FSKit extension status…")
            )
            .font(.system(size: 10.5))
            .foregroundColor(.secondary)
            .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.ntfsSecondaryBackground)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func syncAppState(for drives: [Drive]) {
        if drives.isEmpty {
            appState.state = .idle
        } else if drives.contains(where: { $0.isMounted && !$0.isReadOnly }) {
            appState.state = .mountedReadWrite
        } else if drives.contains(where: { $0.isMounted && $0.isReadOnly }) {
            appState.state = .mountedReadOnly
        } else {
            appState.state = .idle
        }
    }

    private func refreshAll() async {
        await extensionManager.refreshStatus()
        await driveScanner.refresh()
        syncAppState(for: driveScanner.drives)
    }

    private func openMainWindow() {
        NotificationCenter.default.post(name: .thlntfsOpenMainWindow, object: nil)
        MainWindowRegistry.shared.show()
    }

    private func quit() {
        NSApp.terminate(nil)
    }
}
