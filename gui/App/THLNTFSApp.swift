import AppKit
import SwiftUI
import os.log

private let lifecycleLog = Logger(subsystem: AppConstants.mainAppBundleId, category: "Lifecycle")
private let showMainWindowDistributedName = Notification.Name("com.never88gone.thlntfs.showMainWindow")

final class THLNTFSApplicationDelegate: NSObject, NSApplicationDelegate {
    private var singleInstanceGuard: SingleInstanceGuard?

    func applicationWillFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }
        do {
            singleInstanceGuard = try SingleInstanceGuard()
        } catch SingleInstanceGuardError.alreadyRunning {
            lifecycleLog.notice("A second GUI instance was launched; activating existing instance")
            DistributedNotificationCenter.default().postNotificationName(
                showMainWindowDistributedName,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            let myPID = ProcessInfo.processInfo.processIdentifier
            if let running = NSRunningApplication
                .runningApplications(withBundleIdentifier: AppConstants.mainAppBundleId)
                .first(where: { $0.processIdentifier != myPID }) {
                running.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            }
            NSApplication.shared.terminate(nil)
        } catch {
            lifecycleLog.error(
                "Unable to acquire the GUI instance lock: \(error.localizedDescription, privacy: .public)"
            )
            NSApplication.shared.terminate(nil)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return
        }
        DistributedNotificationCenter.default().addObserver(
            forName: showMainWindowDistributedName,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                MainWindowRegistry.shared.show()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainWindowRegistry.shared.show()
        return true
    }
}

/// THLNTFS 主应用入口（App Sandbox + FSKit + 纯 Rust NTFS 引擎）
@main
struct THLNTFSApp: App {
    @NSApplicationDelegateAdaptor(THLNTFSApplicationDelegate.self) private var applicationDelegate
    @StateObject private var appState = AppState()
    @StateObject private var driveScanner = NTFSDriveScanner()
    @StateObject private var extensionManager = FSKitExtensionManager()
    @StateObject private var settings = Settings()
    @StateObject private var diskOpController = DiskOperationController()
    @StateObject private var autoMountManager = AutoMountManager()
    @StateObject private var notificationManager = NotificationManager()

    private let finderOpener = FinderOpener()

    var body: some Scene {
        Window(L10n.tr("main_window_title", isChinese: settings.isChinese), id: "main-window") {
            MainWindowView(
                appState: appState,
                driveScanner: driveScanner,
                extensionManager: extensionManager,
                diskOpController: diskOpController,
                settings: settings,
                finderOpener: finderOpener
            )
            .environment(\.locale, settings.effectiveLocale)
        }
        .defaultSize(width: 900, height: 600)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(settings.isChinese ? "关于 THLNTFS 与联系方式" : "About THLNTFS & Contact") {
                    openAboutAndContactWindow()
                }
            }
            CommandGroup(replacing: .help) {
                Button(settings.isChinese ? "访问官网 (\(AppConstants.officialWebsiteURL))" : "Official Website (\(AppConstants.officialWebsiteURL))") {
                    if let url = URL(string: AppConstants.officialWebsiteURL) {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button(settings.isChinese ? "发送邮件 (\(AppConstants.supportEmail))" : "Email Support (\(AppConstants.supportEmail))") {
                    if let url = URL(string: AppConstants.supportMailtoURL) {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button(settings.isChinese ? "Telegram 频道" : "Telegram Channel") {
                    if let url = URL(string: AppConstants.telegramChannelURL) {
                        NSWorkspace.shared.open(url)
                    }
                }
                Divider()
                Button(settings.isChinese ? "打开“诊断与关于”..." : "Open Diagnostics & About...") {
                    openAboutAndContactWindow()
                }
            }
        }

        SwiftUI.Settings {
            MainPreferencesWindowView(
                settings: settings,
                extensionManager: extensionManager
            )
            .environment(\.locale, settings.effectiveLocale)
        }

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
                    autoMountManager.isAutoMountEnabled = settings.autoMountNewDrives
                    let isUITesting = ProcessInfo.processInfo.arguments.contains("-UITesting")
                    if settings.notificationsEnabled && !isUITesting {
                        notificationManager.requestAuthorization()
                    }
                    await extensionManager.refreshStatus()
                    driveScanner.startPolling()
                }
                .onChange(of: settings.autoMountNewDrives) { enabled in
                    autoMountManager.isAutoMountEnabled = enabled
                }
                .onChange(of: settings.notificationsEnabled) { enabled in
                    if enabled {
                        notificationManager.requestAuthorization()
                    }
                }
                .onChange(of: driveScanner.drives) { newDrives in
                    autoMountManager.handleDiscoveredDrives(
                        drives: newDrives,
                        openFinderOnMount: settings.openFinderOnMount,
                        notificationsEnabled: settings.notificationsEnabled,
                        isChinese: settings.isChinese,
                        finderOpener: finderOpener,
                        notificationManager: notificationManager
                    )
                }
                .onReceive(NotificationCenter.default.publisher(for: .thlntfsOpenSettings)) { _ in
                    openPreferencesWindow()
                }
                .onReceive(NotificationCenter.default.publisher(for: .thlntfsOpenAbout)) { _ in
                    openAboutAndContactWindow()
                }
        }
        .menuBarExtraStyle(.window)
    }

    @MainActor
    private func openPreferencesWindow() {
        PreferencesRouter.shared.open()
    }

    @MainActor
    private func openAboutAndContactWindow() {
        PreferencesRouter.shared.open(tab: .diagnosticsAbout)
    }
}
