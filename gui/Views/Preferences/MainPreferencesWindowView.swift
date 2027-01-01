import SwiftUI

/// 独立的全局偏好设置窗口，提供 4 个专业配置选项卡
public struct MainPreferencesWindowView: View {
    @ObservedObject public var settings: Settings
    @ObservedObject public var extensionManager: FSKitExtensionManager
    @ObservedObject private var router = PreferencesRouter.shared

    public init(
        settings: Settings,
        extensionManager: FSKitExtensionManager
    ) {
        self.settings = settings
        self.extensionManager = extensionManager
    }

    public var body: some View {
        TabView(selection: $router.selectedTab) {
            GeneralSettingsTab(settings: settings)
                .tag(PreferencesTab.general)
                .tabItem {
                    Label(L10n.general(isChinese: settings.isChinese), systemImage: "gearshape")
                }

            DriverPerformanceTab(settings: settings)
                .tag(PreferencesTab.driver)
                .tabItem {
                    Label(L10n.driverPerformance(isChinese: settings.isChinese), systemImage: "bolt.fill")
                }

            ExtensionStatusTab(
                extensionManager: extensionManager,
                settings: settings
            )
            .tag(PreferencesTab.extensionStatus)
            .tabItem {
                Label(
                    settings.isChinese ? "FSKit 系统扩展" : "FSKit Extension",
                    systemImage: "puzzlepiece.extension.fill"
                )
            }

            DiagnosticsAboutTab(
                extensionManager: extensionManager,
                settings: settings
            )
            .tag(PreferencesTab.diagnosticsAbout)
            .tabItem {
                Label(L10n.diagnosticsAbout(isChinese: settings.isChinese), systemImage: "info.circle")
            }
        }
        .frame(width: 580, height: 600)
        .background(PreferencesWindowVisibilityHook())
    }
}

private struct PreferencesWindowVisibilityHook: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                context.coordinator.observe(window: window)
                Task { @MainActor in
                    MainWindowRegistry.shared.isPreferencesVisible = window.isVisible
                }
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator: NSObject {
        private var closeObserver: NSObjectProtocol?
        private var keyObserver: NSObjectProtocol?

        func observe(window: NSWindow) {
            if closeObserver != nil { return }
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    MainWindowRegistry.shared.isPreferencesVisible = false
                    MainWindowRegistry.shared.refreshActivationPolicy()
                }
            }
            keyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: window,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    MainWindowRegistry.shared.isPreferencesVisible = true
                }
            }
        }

        deinit {
            if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
            if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        }
    }
}
