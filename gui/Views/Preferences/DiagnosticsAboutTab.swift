import SwiftUI
import AppKit

/// 偏好设置 - 扩展自检、关于信息与第三方开源致谢（仅含 Apache-2.0 / MIT 许可组件）。
public struct DiagnosticsAboutTab: View {
    @ObservedObject public var extensionManager: FSKitExtensionManager
    @ObservedObject public var settings: Settings
    @Environment(\.locale) private var locale
    @State private var emailCopied = false

    private var isChinese: Bool {
        locale.identifier.hasPrefix("zh")
    }

    private var productVersion: ProductVersion {
        ProductVersion.current()
    }

    private var versionLabel: String {
        let release = productVersion.release == "Unknown" ? "1.0.0" : productVersion.release
        let build = productVersion.build
        if build == "Unknown" || build == release {
            return release
        }
        return "\(release) (\(build))"
    }

    private struct OpenSourceLib: Identifiable {
        let id: String
        let name: String
        let license: String
        let descZh: String
        let descEn: String
        let url: String
    }

    private let thirdPartyLibs: [OpenSourceLib] = [
        OpenSourceLib(
            id: "rust-fs-ntfs",
            name: "rust-fs-ntfs",
            license: "Apache-2.0 / MIT",
            descZh: "纯 Rust 实现的用户态 NTFS 读写驱动引擎，支持 MFT、B-Tree 目录索引与持久化",
            descEn: "Pure Rust user-space NTFS read/write engine supporting MFT, B-Tree indexes, and allocation",
            url: "https://crates.io/crates/rust-fs-ntfs"
        ),
        OpenSourceLib(
            id: "rust-fs-core",
            name: "rust-fs-core",
            license: "Apache-2.0 / MIT",
            descZh: "提供统一块设备缓存、文件系统元数据抽象与错误语义定义",
            descEn: "Core filesystem traits, block caching layer, and POSIX-style error definitions",
            url: "https://crates.io/crates/rust-fs-core"
        ),
        OpenSourceLib(
            id: "libc",
            name: "libc",
            license: "MIT / Apache-2.0",
            descZh: "Rust 与 C ABI 跨语言互操作基础类型绑定库",
            descEn: "Raw FFI bindings to platform C types and POSIX constants for Rust",
            url: "https://crates.io/crates/libc"
        ),
        OpenSourceLib(
            id: "log",
            name: "log",
            license: "MIT / Apache-2.0",
            descZh: "Rust 轻量级结构化日志门面库",
            descEn: "Lightweight logging facade for Rust libraries",
            url: "https://crates.io/crates/log"
        )
    ]

    @MainActor
    public init(
        extensionManager: FSKitExtensionManager,
        settings: Settings? = nil
    ) {
        self.extensionManager = extensionManager
        self.settings = settings ?? Settings()
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                settingGroup(
                    title: isChinese ? "沙箱与系统扩展自检" : "Sandbox & Extension Health",
                    icon: "heart.text.square.fill"
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(isChinese ? "FSKit 文件系统模块实时状态" : "FSKit Module Live Status")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(extensionManager.state.localizedSummary(isChinese: isChinese))
                                    .font(.system(size: 10.5))
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button(isChinese ? "重新检测" : "Refresh") {
                                Task { await extensionManager.refreshStatus() }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.ntfsBlue)
                        }

                        HStack(spacing: 12) {
                            statusPill(
                                label: "App Sandbox",
                                value: isChinese ? "已启用" : "Enabled",
                                isHealthy: true
                            )
                            statusPill(
                                label: "FSKit (macOS 15.4+)",
                                value: extensionManager.isReady ? (isChinese ? "已就绪" : "Ready") : (isChinese ? "待开启" : "Pending"),
                                isHealthy: extensionManager.isReady
                            )
                        }
                    }
                }

                settingGroup(title: L10n.tr("about_group_title", isChinese: isChinese), icon: "info.circle.fill") {
                    HStack(spacing: 16) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.ntfsBlue.opacity(0.12))
                                .frame(width: 56, height: 56)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .stroke(Color.ntfsBlue.opacity(0.25), lineWidth: 1)
                                )
                            Image(systemName: "externaldrive.badge.checkmark")
                                .font(.system(size: 28))
                                .foregroundColor(Color.ntfsBlue)
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(L10n.appName(isChinese: isChinese))
                                .font(.system(size: 15, weight: .bold))
                            Text(isChinese ? "版本 \(versionLabel) (FSKit 原生沙箱架构)" : "Version \(versionLabel) (Native FSKit Sandbox)")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            Text(
                                isChinese
                                    ? "最低系统要求：macOS \(AppConstants.minimumMacOSVersion)+ (Apple Silicon & Intel)"
                                    : "Requires macOS \(AppConstants.minimumMacOSVersion)+ (Apple Silicon & Intel)"
                            )
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                            .accessibilityIdentifier("about_min_os")

                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.seal.fill")
                                    .font(.system(size: 11))
                                    .foregroundColor(Color.ntfsGreen)
                                Text(isChinese ? "零内核扩展 · 免关闭 SIP · Mac App Store 合规分发" : "Zero KEXT · SIP Intact · App Store Ready")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundColor(Color.ntfsGreen)
                            }
                        }

                        Spacer()
                    }
                }

                settingGroup(
                    title: isChinese ? "联系方式与支持" : "Contact & Support",
                    icon: "bubble.left.and.bubble.right.fill"
                ) {
                    VStack(spacing: 8) {
                        contactRow(
                            title: isChinese ? "官方网站" : "Official Website",
                            value: AppConstants.officialWebsiteURL,
                            icon: "globe",
                            iconColor: Color.ntfsBlue,
                            urlString: AppConstants.officialWebsiteURL
                        )

                        contactEmailRow()

                        contactRow(
                            title: isChinese ? "Telegram 频道" : "Telegram Channel",
                            value: AppConstants.telegramChannelURL,
                            icon: "paperplane.fill",
                            iconColor: Color(red: 0.16, green: 0.62, blue: 0.90),
                            urlString: AppConstants.telegramChannelURL
                        )
                    }
                }

                settingGroup(title: L10n.tr("third_party_group_title", isChinese: isChinese), icon: "shippingbox.fill") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(isChinese ? "THLNTFS 引擎仅包含以下宽松许可（Apache-2.0 / MIT）的纯 Rust 开源组件：" : "THLNTFS integrates the following permissive (Apache-2.0 / MIT) Rust libraries:")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        VStack(spacing: 8) {
                            ForEach(thirdPartyLibs) { lib in
                                libraryRow(lib)
                            }
                        }

                        Divider()
                            .padding(.vertical, 2)

                        HStack {
                            Spacer()
                            Button {
                                openThirdPartyLicenseFile()
                            } label: {
                                Label(L10n.tr("view_license_file", isChinese: isChinese), systemImage: "doc.text.magnifyingglass")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(.link)
                            Spacer()
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(Color.ntfsMainBackground)
    }

    private func contactRow(
        title: String,
        value: String,
        icon: String,
        iconColor: Color,
        urlString: String
    ) -> some View {
        Button {
            if let url = URL(string: urlString) {
                NSWorkspace.shared.open(url)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(iconColor)
                    .frame(width: 24, height: 24)
                    .background(iconColor.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.primary)
                    Text(value)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(Color.ntfsBlue)
                }

                Spacer()

                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            }
            .padding(8)
            .background(Color.ntfsSecondaryBackground.opacity(0.6))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help(urlString)
    }

    private func contactEmailRow() -> some View {
        HStack(spacing: 10) {
            Button {
                if let url = URL(string: AppConstants.supportMailtoURL) {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "envelope.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color.ntfsGreen)
                        .frame(width: 24, height: 24)
                        .background(Color.ntfsGreen.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                    VStack(alignment: .leading, spacing: 1) {
                        Text(isChinese ? "支持邮箱" : "Support Email")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.primary)
                        Text(AppConstants.supportEmail)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(Color.ntfsBlue)
                    }

                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(AppConstants.supportMailtoURL)

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(AppConstants.supportEmail, forType: .string)
                emailCopied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    emailCopied = false
                }
            } label: {
                Text(emailCopied ? (isChinese ? "已复制" : "Copied") : (isChinese ? "复制" : "Copy"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(emailCopied ? Color.ntfsGreen : .secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.ntfsBadgeBackground)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)

            Button {
                if let url = URL(string: AppConstants.supportMailtoURL) {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help(AppConstants.supportMailtoURL)
        }
        .padding(8)
        .background(Color.ntfsSecondaryBackground.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func statusPill(label: String, value: String, isHealthy: Bool) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(isHealthy ? Color.ntfsGreen : Color.ntfsOrange)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.ntfsSecondaryBackground)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func libraryRow(_ lib: OpenSourceLib) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(lib.name)
                        .font(.system(size: 12, weight: .semibold))
                    Text(lib.license)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.ntfsBlue.opacity(0.12))
                        .foregroundColor(Color.ntfsBlue)
                        .clipShape(Capsule())
                }
                Text(isChinese ? lib.descZh : lib.descEn)
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }

            Spacer()

            Button {
                if let url = URL(string: lib.url) {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help(lib.url)
        }
        .padding(8)
        .background(Color.ntfsSecondaryBackground.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func openThirdPartyLicenseFile() {
        if let bundleUrl = Bundle.main.url(forResource: "THIRD_PARTY_LICENSES", withExtension: "md") {
            NSWorkspace.shared.open(bundleUrl)
            return
        }
        if let fallbackUrl = URL(string: "https://github.com/never88gone/thlntfs/blob/main/THIRD_PARTY_LICENSES.md") {
            NSWorkspace.shared.open(fallbackUrl)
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
