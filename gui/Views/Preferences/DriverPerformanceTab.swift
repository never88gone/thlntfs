import SwiftUI

/// 偏好设置 - 真实引擎架构与运行时安全策略（仅展示实际生效参数，不含无效空开关）
public struct DriverPerformanceTab: View {
    @ObservedObject public var settings: Settings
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
                    title: isChinese ? "当前生效的文件系统引擎" : "Active Filesystem Engine",
                    icon: "cpu"
                ) {
                    VStack(spacing: 8) {
                        policyCard(
                            icon: "checkmark.seal.fill",
                            iconColor: Color.ntfsBlue,
                            name: isChinese ? "Apple FSKit + rust-fs-ntfs (纯 Rust 引擎)" : "Apple FSKit + rust-fs-ntfs (Pure Rust)",
                            desc: isChinese
                                ? "完全运行在受控 App Sandbox 用户态空间，原生支持 MFT 解析、$INDEX_ALLOCATION B-Tree 索引与大文件动态扩展。"
                                : "Runs strictly inside App Sandbox user space with MFT parsing, B-Tree index updates, and dynamic data-run expansion.",
                            badge: isChinese ? "当前运行" : "Active"
                        )

                        policyCard(
                            icon: "shield.lefthalf.filled",
                            iconColor: Color.ntfsGreen,
                            name: isChinese ? "$LogFile 安全回放与保护回退" : "Safe $LogFile Replay & Read-Only Fallback",
                            desc: isChinese
                                ? "挂载时自动尝试安全的 $LogFile 日志回放；若检测到休眠锁或严重元数据不一致，自动保护性只读降级防止损坏源卷。"
                                : "Replays clean $LogFile entries on mount and falls back to read-only protection if Windows hibernation locks are active.",
                            badge: isChinese ? "始终启用" : "Enforced"
                        )
                    }
                }

                settingGroup(
                    title: isChinese ? "内置块缓存与持久化保证" : "Block Cache & Persistence Guarantees",
                    icon: "speedometer"
                ) {
                    VStack(spacing: 10) {
                        metricRow(
                            icon: "square.stack.3d.down.right.fill",
                            color: Color.ntfsTeal,
                            title: isChinese ? "用户态 LRU 块缓存容量" : "User-Space LRU Block Cache",
                            subtitle: isChinese
                                ? "当前引擎固定分配 8,192 个块缓存槽位（约 32 MiB）以兼顾随机读写命中率与低内存占用"
                                : "Engine allocates 8,192 block cache slots (~32 MiB) balancing random I/O locality with low footprint",
                            value: "32 MiB"
                        )

                        metricRow(
                            icon: "bolt.fill",
                            color: Color.ntfsGreen,
                            title: isChinese ? "元数据修改与卸载强制同步" : "Sync on Metadata Mutation & Unmount",
                            subtitle: isChinese
                                ? "删除、重命名与安全卸载期间强制将脏块和日志刷回物理扇区，保障数据持久化"
                                : "Flushes dirty blocks to physical sectors during remove, rename, and unmount",
                            value: isChinese ? "始终开启" : "Always On"
                        )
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

    private func policyCard(icon: String, iconColor: Color, name: String, desc: String, badge: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16))
                .foregroundColor(iconColor)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.primary)

                    Text(badge)
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(iconColor.opacity(0.14))
                        .foregroundColor(iconColor)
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
    }

    private func metricRow(icon: String, color: Color, title: String, subtitle: String, value: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(color.opacity(0.12))
                    .frame(width: 32, height: 32)
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .foregroundColor(color)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            }

            Spacer()

            Text(value)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(color.opacity(0.12))
                .foregroundColor(color)
                .clipShape(Capsule())
                .accessibilityIdentifier("driver_metric_\(value)")
        }
        .padding(10)
        .background(Color.ntfsSecondaryBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
