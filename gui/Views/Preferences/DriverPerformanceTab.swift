import SwiftUI

/// 偏好设置 - 驱动引擎与 I/O 缓存参数选项卡（2.0 FSKit + rust-fs-ntfs 架构）。
public struct DriverPerformanceTab: View {
    @ObservedObject public var settings: Settings
    @State private var selectedProfile: String = "fskit-rust"
    @State private var cacheSizeIndex: Int = 1
    @State private var syncOnUnmountEnabled: Bool = true
    @Environment(\.locale) private var locale

    private var isChinese: Bool {
        locale.identifier.hasPrefix("zh")
    }

    public init(settings: Settings) {
        self.settings = settings
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                settingGroup(
                    title: isChinese ? "核心文件系统引擎" : "Core Filesystem Engine",
                    icon: "cpu"
                ) {
                    VStack(spacing: 8) {
                        driverOptionCard(
                            id: "fskit-rust",
                            name: isChinese ? "FSKit + rust-fs-ntfs (纯 Rust 引擎)" : "FSKit + rust-fs-ntfs (Pure Rust Engine)",
                            desc: isChinese
                                ? "基于 Apple 原生用户态文件系统框架运行，内存安全且支持 B-Tree 索引与实时日志回放。"
                                : "Runs inside Apple's native user-space FSKit sandbox with memory-safe B-Tree and journal support.",
                            badge: isChinese ? "默认推荐" : "Recommended"
                        )

                        driverOptionCard(
                            id: "readonly-safe",
                            name: isChinese ? "安全只读保护策略" : "Safe Read-Only Fallback",
                            desc: isChinese
                                ? "检测到 Windows 快速启动休眠或脏位标志时，保留安全只读访问以避免破坏源卷。"
                                : "Preserves read-only protection when Windows Fast Startup hibernation or dirty flags are detected.",
                            badge: isChinese ? "数据保护" : "Safe Guard"
                        )
                    }
                }

                settingGroup(
                    title: isChinese ? "块缓存与刷新策略" : "Block Cache & Sync Strategy",
                    icon: "speedometer"
                ) {
                    VStack(spacing: 10) {
                        HStack {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.ntfsTeal.opacity(0.12))
                                    .frame(width: 32, height: 32)
                                Image(systemName: "square.stack.3d.down.right.fill")
                                    .font(.system(size: 14))
                                    .foregroundColor(Color.ntfsTeal)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(isChinese ? "LRU 块缓存容量" : "LRU Block Cache Capacity")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(isChinese ? "控制用户态块读取与元数据 MFT 缓存占用上限" : "Controls upper bound for user-space block and MFT metadata cache")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            Picker("", selection: $cacheSizeIndex) {
                                Text("8 MB (轻量)").tag(0)
                                Text("16 MB (均衡)").tag(1)
                                Text("32 MB (高性能)").tag(2)
                            }
                            .pickerStyle(.menu)
                            .frame(width: 170)
                        }
                        .padding(10)
                        .background(Color.ntfsSecondaryBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                        HStack(alignment: .center, spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.ntfsGreen.opacity(0.12))
                                    .frame(width: 32, height: 32)
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 15))
                                    .foregroundColor(Color.ntfsGreen)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(isChinese ? "卸载前强制全量落盘" : "Flush Writes Before Unmount")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(isChinese ? "在 FSKit deactivateVolume 期间强制刷新所有脏块，保障拔盘数据完整" : "Flushes all pending metadata and file blocks during FSKit deactivateVolume")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            Toggle("", isOn: $syncOnUnmountEnabled)
                                .toggleStyle(.switch)
                                .labelsHidden()
                        }
                        .padding(10)
                        .background(Color.ntfsSecondaryBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
            .padding(20)
        }
        .background(Color.ntfsMainBackground)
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

    private func driverOptionCard(id: String, name: String, desc: String, badge: String) -> some View {
        Button(action: { selectedProfile = id }) {
            HStack(spacing: 12) {
                Image(systemName: selectedProfile == id ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 16))
                    .foregroundColor(selectedProfile == id ? Color.ntfsBlue : .secondary)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(.primary)

                        Text(badge)
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(selectedProfile == id ? Color.ntfsBlue.opacity(0.15) : Color.ntfsBadgeBackground)
                            .foregroundColor(selectedProfile == id ? Color.ntfsBlue : .secondary)
                            .clipShape(Capsule())
                    }

                    Text(desc)
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                }

                Spacer()
            }
            .padding(10)
            .background(Color.ntfsSecondaryBackground)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(selectedProfile == id ? Color.ntfsBlue.opacity(0.4) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
