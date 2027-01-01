import SwiftUI
import AppKit

/// 菜单栏卡片底部工具栏
public struct PopoverFooterView: View {
    @ObservedObject public var extensionManager: FSKitExtensionManager
    @ObservedObject public var settings: Settings
    public let onOpenSettings: () -> Void
    public let onOpenAbout: () -> Void
    public let onOpenMainWindow: () -> Void
    public let onRefresh: () -> Void
    public let onQuit: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    public init(
        extensionManager: FSKitExtensionManager,
        settings: Settings,
        onOpenSettings: @escaping () -> Void,
        onOpenAbout: @escaping () -> Void = {
            NotificationCenter.default.post(name: .thlntfsOpenAbout, object: nil)
        },
        onOpenMainWindow: @escaping () -> Void,
        onRefresh: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.extensionManager = extensionManager
        self.settings = settings
        self.onOpenSettings = onOpenSettings
        self.onOpenAbout = onOpenAbout
        self.onOpenMainWindow = onOpenMainWindow
        self.onRefresh = onRefresh
        self.onQuit = onQuit
    }

    public var body: some View {
        HStack(spacing: 5) {
            Button(action: onOpenMainWindow) {
                Image(systemName: "macwindow.on.rectangle")
            }
            .buttonStyle(.glassIcon(colorScheme: colorScheme))
            .accessibilityLabel(L10n.tr("open_main_window", isChinese: settings.isChinese))
            .help(L10n.openMainWindow(isChinese: settings.isChinese))

            Button(action: onOpenAbout) {
                Image(systemName: "info.circle")
            }
            .buttonStyle(.glassIcon(colorScheme: colorScheme))
            .accessibilityLabel(settings.isChinese ? "关于与联系方式" : "About & Contact")
            .help(settings.isChinese ? "关于与联系方式" : "About & Contact")

            Button(action: onOpenSettings) {
                SettingsGearGlyph(color: .secondary)
            }
            .buttonStyle(.glassIcon(colorScheme: colorScheme))
            .accessibilityLabel(L10n.tr("settings", isChinese: settings.isChinese))
            .help(TooltipCopy.text(for: .settings, isChinese: settings.isChinese))

            Button {
                onRefresh()
                Task { await extensionManager.refreshStatus() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                    Text(settings.isChinese ? "刷新状态" : "Refresh")
                }
                .frame(maxWidth: .infinity)
                .frame(height: 28)
            }
            .buttonStyle(.glassFooter(colorScheme: colorScheme))

            Button(action: onQuit) {
                Text(L10n.tr("quit", isChinese: settings.isChinese)).frame(height: 28)
            }
            .buttonStyle(.glassFooter(colorScheme: colorScheme))
            .help(TooltipCopy.text(for: .quit, isChinese: settings.isChinese))
        }
    }
}
