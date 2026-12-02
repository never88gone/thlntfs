import SwiftUI

/// 2.0 引导用户开启 FSKit 系统扩展的视图（代替原 Root Helper 安装页）
public struct FSKitSetupView: View {
    @ObservedObject public var extensionManager: FSKitExtensionManager
    @ObservedObject public var settings: Settings
    public let onOpenMainWindow: () -> Void
    public let onQuit: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    public init(
        extensionManager: FSKitExtensionManager,
        settings: Settings,
        onOpenMainWindow: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.extensionManager = extensionManager
        self.settings = settings
        self.onOpenMainWindow = onOpenMainWindow
        self.onQuit = onQuit
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Color.ntfsBlue)

                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("fskit_setup_title", isChinese: settings.isChinese))
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(statusSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            Text(L10n.tr("fskit_setup_guide", isChinese: settings.isChinese))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    extensionManager.openSystemExtensionSettings()
                } label: {
                    Text(L10n.tr("fskit_open_settings_btn", isChinese: settings.isChinese))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.ntfsBlue)

                Button {
                    Task { await extensionManager.refreshStatus() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.glassIcon(colorScheme: colorScheme))
                .help(L10n.tr("refresh", isChinese: settings.isChinese))
            }

            Divider()

            HStack {
                Button(L10n.tr("open_main_window", isChinese: settings.isChinese), action: onOpenMainWindow)
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                Spacer()
                Button(L10n.tr("quit", isChinese: settings.isChinese), action: onQuit)
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    private var statusSubtitle: String {
        let isZh = settings.isChinese
        switch extensionManager.state {
        case .checking:
            return L10n.tr("fskit_state_checking", isChinese: isZh)
        case .enabled:
            return L10n.tr("fskit_state_enabled", isChinese: isZh)
        case .disabled:
            return L10n.tr("fskit_state_disabled", isChinese: isZh)
        case .notInstalled:
            return L10n.tr("fskit_state_not_installed", isChinese: isZh)
        case .error(let msg):
            return msg
        }
    }
}
