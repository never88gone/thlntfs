import SwiftUI

public enum PreferencesTab: String, Hashable, Sendable {
    case general
    case driver
    case extensionStatus
    case diagnosticsAbout
}

@MainActor
public final class PreferencesRouter: ObservableObject {
    public static let shared = PreferencesRouter()
    @Published public var selectedTab: PreferencesTab = .general
    private var openHandler: (() -> Void)?

    private init() {}

    public func registerOpenHandler(_ handler: @escaping () -> Void) {
        self.openHandler = handler
    }

    public func open(tab: PreferencesTab? = nil) {
        if let tab {
            selectedTab = tab
        }
        MainWindowRegistry.shared.isPreferencesVisible = true
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let openHandler {
            openHandler()
            return
        }
        // 兜底触发原生设置菜单或选择器
        if let appSubmenu = NSApp.mainMenu?.item(at: 0)?.submenu,
           let settingsItem = appSubmenu.items.first(where: { $0.keyEquivalent == "," }) {
            NSApp.sendAction(settingsItem.action ?? Selector(("showSettingsWindow:")), to: settingsItem.target, from: settingsItem)
            return
        }
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    }
}

public extension Notification.Name {
    static let thlntfsOpenSettings = Notification.Name("\(AppConstants.settingsKeyPrefix).openSettings")
    static let thlntfsOpenAbout = Notification.Name("\(AppConstants.settingsKeyPrefix).openAbout")
    static let thlntfsOpenMainWindow = Notification.Name("\(AppConstants.settingsKeyPrefix).openMainWindow")
}
