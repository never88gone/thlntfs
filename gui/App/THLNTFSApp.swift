import AppKit
import SwiftUI
import os.log

private let lifecycleLog = Logger(subsystem: AppConstants.mainAppBundleId, category: "Lifecycle")

final class THLNTFSApplicationDelegate: NSObject, NSApplicationDelegate {
    private var singleInstanceGuard: SingleInstanceGuard?

    func applicationWillFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }
        do {
            singleInstanceGuard = try SingleInstanceGuard()
        } catch SingleInstanceGuardError.alreadyRunning {
            lifecycleLog.notice("A second GUI instance was blocked")
            NSApplication.shared.terminate(nil)
        } catch {
            lifecycleLog.error(
                "Unable to acquire the GUI instance lock: \(error.localizedDescription, privacy: .public)"
            )
            NSApplication.shared.terminate(nil)
        }
    }
}

/// THLNTFS 2.0 主应用入口（App Sandbox + FSKit + 纯 Rust NTFS 引擎）
@main
struct THLNTFSApp: App {
    @NSApplicationDelegateAdaptor(THLNTFSApplicationDelegate.self) private var applicationDelegate
    @StateObject private var appState = AppState()
    @StateObject private var driveScanner = NTFSDriveScanner()
    @StateObject private var extensionManager = FSKitExtensionManager()
    @StateObject private var settings = Settings()
    @StateObject private var diskOpController = DiskOperationController()
    @StateObject private var startupManager = StartupDiskManager()
    @StateObject private var autoMountManager = AutoMountManager()
    @StateObject private var notificationManager = NotificationManager()

    private let finderOpener = FinderOpener()

    var body: some Scene {
        // 主管理窗口：现代化磁盘管理独立界面
        Window(L10n.tr("main_window_title", isChinese: settings.isChinese), id: "main-window") {
            MainWindowView(
                appState: appState,
                driveScanner: driveScanner,
                extensionManager: extensionManager,
                diskOpController: diskOpController,
                startupManager: startupManager,
                settings: settings,
                finderOpener: finderOpener
            )
            .environment(\.locale, settings.effectiveLocale)
        }
        .defaultSize(width: 900, height: 600)

        // 偏好设置独立窗口
        SwiftUI.Settings {
            MainPreferencesWindowView(
                settings: settings,
                extensionManager: extensionManager
            )
            .environment(\.locale, settings.effectiveLocale)
        }

        // 菜单栏常驻弹出卡片
        MenuBarExtra {
            PopoverContentView(
                appState: appState,
                driveScanner: driveScanner,
                extensionManager: extensionManager,
                settings: settings,
                finderOpener: finderOpener,
                onOpenSettings: openPreferencesWindow
            )
            .popoverGlassBackground()
            .environment(\.locale, settings.effectiveLocale)
        } label: {
            StatusIconView(state: extensionManager.isReady ? appState.state : .error)
                .accessibilityLabel("THLNTFS")
                .task {
                    guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
                        return
                    }
                    notificationManager.requestAuthorization()
                    await extensionManager.refreshStatus()
                    driveScanner.startPolling()
                }
                .onChange(of: driveScanner.drives) { newDrives in
                    autoMountManager.handleDiscoveredDrives(
                        drives: newDrives,
                        openFinderOnMount: settings.openFinderOnMount,
                        finderOpener: finderOpener,
                        notificationManager: notificationManager
                    )
                }
                .onReceive(NotificationCenter.default.publisher(for: .thlntfsOpenSettings)) { _ in
                    openPreferencesWindow()
                }
        }
        .menuBarExtraStyle(.window)
    }

    @MainActor
    private func openPreferencesWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if #available(macOS 14.0, *) {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        } else {
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
    }
}
