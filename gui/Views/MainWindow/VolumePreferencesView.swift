import SwiftUI

/// 卷真实控制与 FSKit 挂载策略展示卡片（仅保留真实可用控制与客观策略，无虚假开关）
public struct VolumePreferencesView: View {
    @Binding public var partition: DiskPartition
    public var onSpotlightToggled: ((Bool) -> Bool)?
    @Environment(\.locale) private var locale

    private var isChinese: Bool {
        locale.identifier.hasPrefix("zh")
    }

    public init(
        partition: Binding<DiskPartition>,
        onSpotlightToggled: ((Bool) -> Bool)? = nil
    ) {
        self._partition = partition
        self.onSpotlightToggled = onSpotlightToggled
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(isChinese ? "卷管理与系统策略" : "Volume Control & Policies", systemImage: "slider.horizontal.3")
                .font(.system(size: 13, weight: .semibold))

            VStack(spacing: 8) {
                toggleCard(
                    icon: "magnifyingglass.circle.fill",
                    title: isChinese ? "停用此卷的 Spotlight 索引" : "Disable Spotlight Indexing on Volume",
                    subtitle: isChinese
                        ? "在磁盘根目录写入或移除 .metadata_never_index（沙盒模式下首次需授权该卷目录）"
                        : "Creates or removes .metadata_never_index at the volume root (requires folder grant in Sandbox)",
                    isOn: Binding(
                        get: { partition.spotlightDisabled },
                        set: { desired in
                            let applied = onSpotlightToggled?(desired) ?? false
                            if applied {
                                partition.spotlightDisabled = desired
                            }
                        }
                    ),
                    isDisabled: partition.isInternal || !partition.isMounted || partition.isReadOnly
                )

                policyRow(
                    icon: "person.crop.circle.badge.checkmark",
                    title: L10n.tr("pref_ignore_ownership", isChinese: isChinese),
                    subtitle: isChinese
                        ? "由 FSVolumeAlwaysIgnoreOwnership 策略控制，挂载 NTFS 卷时自动匹配当前登录用户权限"
                        : "Enforced by FSKit volume policy (FSVolumeAlwaysIgnoreOwnership) for seamless user access",
                    badge: partition.fileSystem.isNTFS
                        ? (isChinese ? "已强制启用" : "Always Active")
                        : (isChinese ? "由系统管理" : "System Managed"),
                    badgeColor: Color.ntfsGreen
                )

                policyRow(
                    icon: "lock.shield.fill",
                    title: isChinese ? "当前文件系统挂载模式" : "Active Filesystem Mode",
                    subtitle: isChinese
                        ? (partition.isReadOnly ? "当前处于只读保护状态，无法执行文件写入或改名" : "已按原生用户态读/写模式接入，支持新建、修改、删除与同步落盘")
                        : (partition.isReadOnly ? "Mounted read-only; writes and renames are protected" : "Mounted read/write via user-space engine with full sync"),
                    badge: partition.isMounted
                        ? (partition.isReadOnly ? (isChinese ? "只读" : "Read-Only") : (isChinese ? "读/写" : "Read/Write"))
                        : (isChinese ? "未挂载" : "Unmounted"),
                    badgeColor: partition.isReadOnly ? Color.ntfsOrange : Color.ntfsBlue
                )
            }
        }
        .ntfsCardStyle(cornerRadius: 12, padding: 16)
    }

    private func toggleCard(
        icon: String,
        title: String,
        subtitle: String,
        isOn: Binding<Bool>,
        isDisabled: Bool = false
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isDisabled ? Color.secondary.opacity(0.08) : Color.ntfsBlue.opacity(0.12))
                    .frame(width: 32, height: 32)
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .foregroundColor(isDisabled ? .secondary.opacity(0.5) : Color.ntfsBlue)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(isDisabled ? .secondary : .primary)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            }

            Spacer()

            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(isDisabled)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.ntfsSecondaryBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func policyRow(
        icon: String,
        title: String,
        subtitle: String,
        badge: String,
        badgeColor: Color
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(badgeColor.opacity(0.12))
                    .frame(width: 32, height: 32)
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .foregroundColor(badgeColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            }

            Spacer()

            Text(badge)
                .font(.system(size: 10.5, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(badgeColor.opacity(0.12))
                .foregroundColor(badgeColor)
                .clipShape(Capsule())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.ntfsSecondaryBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
