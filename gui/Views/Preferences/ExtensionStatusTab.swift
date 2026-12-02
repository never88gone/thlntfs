import SwiftUI

/// 偏好设置 - FSKit 扩展与沙箱安全选项卡（取代原 v1.0 特权隔离选项卡）
public struct ExtensionStatusTab: View {
    @ObservedObject public var extensionManager: FSKitExtensionManager
    @ObservedObject public var settings: Settings
    @Environment(\.locale) private var locale

    private var isChinese: Bool {
        locale.identifier.hasPrefix("zh")
    }

    public init(extensionManager: FSKitExtensionManager, settings: Settings) {
        self.extensionManager = extensionManager
        self.settings = settings
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                settingGroup(title: L10n.tr("fskit_group_title", isChinese: isChinese), icon: "puzzlepiece.extension.fill") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            Image(systemName: extensionManager.isReady ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 24))
                                .foregroundColor(extensionManager.isReady ? Color.ntfsGreen : Color.ntfsOrange)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.tr("fskit_module_name", isChinese: isChinese))
                                    .font(.system(size: 13, weight: .semibold))
                                Text(statusDescription)
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                            Spacer()

                            Button(L10n.tr("fskit_open_settings_btn", isChinese: isChinese)) {
                                extensionManager.openSystemExtensionSettings()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.ntfsBlue)
                        }

                        Divider()

                        HStack {
                            Text(L10n.tr("fskit_sandbox_badge", isChinese: isChinese))
                                .font(.system(size: 11))
                                .foregroundColor(Color.ntfsGreen)
                            Spacer()
                            Button(L10n.tr("refresh", isChinese: isChinese)) {
                                Task { await extensionManager.refreshStatus() }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(Color.ntfsMainBackground)
        .task {
            await extensionManager.refreshStatus()
        }
    }

    private var statusDescription: String {
        switch extensionManager.state {
        case .checking:
            return L10n.tr("fskit_state_checking", isChinese: isChinese)
        case .enabled:
            return L10n.tr("fskit_state_enabled", isChinese: isChinese)
        case .disabled:
            return L10n.tr("fskit_state_disabled", isChinese: isChinese)
        case .notInstalled:
            return L10n.tr("fskit_state_not_installed", isChinese: isChinese)
        case .error(let msg):
            return msg
        }
    }

    private func settingGroup<Content: View>(
        title: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .padding(12)
            .ntfsCardStyle(cornerRadius: 12, padding: 0)
        }
    }
}
