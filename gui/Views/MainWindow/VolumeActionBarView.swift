import SwiftUI

/// 卷顶部核心操作按钮栏（仅呈现当前权限下真实可执行的操作，不含虚假占位入口）
public struct VolumeActionBarView: View {
    public let partition: DiskPartition
    public let isSandboxed: Bool
    public var onMount: () -> Void
    public var onUnmount: () -> Void
    public var onOpenFinder: () -> Void
    public var onOpenDiskUtility: () -> Void
    public var onVerifyRepair: () -> Void
    public var onErase: () -> Void
    @Environment(\.locale) private var locale

    private var isChinese: Bool {
        locale.identifier.hasPrefix("zh")
    }

    public init(
        partition: DiskPartition,
        isSandboxed: Bool = SystemDiskScanner.isSandboxed,
        onMount: @escaping () -> Void = {},
        onUnmount: @escaping () -> Void = {},
        onOpenFinder: @escaping () -> Void = {},
        onOpenDiskUtility: @escaping () -> Void = {},
        onVerifyRepair: @escaping () -> Void = {},
        onErase: @escaping () -> Void = {}
    ) {
        self.partition = partition
        self.isSandboxed = isSandboxed
        self.onMount = onMount
        self.onUnmount = onUnmount
        self.onOpenFinder = onOpenFinder
        self.onOpenDiskUtility = onOpenDiskUtility
        self.onVerifyRepair = onVerifyRepair
        self.onErase = onErase
    }

    public var body: some View {
        HStack(spacing: 10) {
            if partition.isMounted {
                if !isSandboxed && partition.fileSystem.isNTFS && partition.isReadOnly && !partition.isInternal {
                    Button(action: onMount) {
                        HStack(spacing: 6) {
                            Image(systemName: "pencil.and.outline")
                                .font(.system(size: 11, weight: .bold))
                            Text(isChinese ? "切换为读/写" : "Enable Read/Write")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.ntfsBlue)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                        .shadow(color: Color.ntfsBlue.opacity(0.3), radius: 4, x: 0, y: 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("切换为读/写")
                }

                if !partition.isInternal {
                    Button(action: onUnmount) {
                        HStack(spacing: 6) {
                            Image(systemName: "eject.fill")
                                .font(.system(size: 11, weight: .bold))
                            Text(L10n.unmount(isChinese: isChinese))
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.ntfsRed)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                        .shadow(color: Color.ntfsRed.opacity(0.3), radius: 4, x: 0, y: 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("卸载")
                    .accessibilityLabel(L10n.unmount(isChinese: isChinese))
                }
            } else if !isSandboxed && !partition.isInternal {
                Button(action: onMount) {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 11, weight: .bold))
                        Text(L10n.mount(isChinese: isChinese))
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.ntfsBlue)
                    .foregroundColor(.white)
                    .clipShape(Capsule())
                    .shadow(color: Color.ntfsBlue.opacity(0.3), radius: 4, x: 0, y: 2)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("挂载 (读/写)")
                .accessibilityLabel(L10n.mount(isChinese: isChinese))
            }

            // 在访达中打开
            actionButton(
                title: L10n.openInFinder(isChinese: isChinese),
                icon: "folder.fill",
                isEnabled: partition.isMounted,
                action: onOpenFinder
            )

            // 沙盒环境下直达苹果原生“磁盘工具”执行装载、急救修复与格式化；非沙盒环境下允许直接调用
            if isSandboxed {
                if !partition.isInternal {
                    actionButton(
                        title: isChinese ? "在磁盘工具打开" : "Disk Utility",
                        icon: "wrench.and.screwdriver.fill",
                        isEnabled: true,
                        action: onOpenDiskUtility
                    )
                }
            } else {
                actionButton(
                    title: L10n.verifyAndRepair(isChinese: isChinese),
                    icon: "stethoscope",
                    isEnabled: !partition.isInternal,
                    action: onVerifyRepair
                )

                actionButton(
                    title: L10n.erase(isChinese: isChinese),
                    icon: "trash",
                    isEnabled: !partition.isInternal,
                    action: onErase
                )
            }

            Spacer()
        }
        .padding(.vertical, 4)
    }

    private func actionButton(
        title: String,
        icon: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Color.ntfsSecondaryBackground)
            .foregroundColor(isEnabled ? .primary : .secondary.opacity(0.6))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.ntfsBorderColor, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.02), radius: 2, x: 0, y: 1)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityIdentifier(title)
        .accessibilityLabel(title)
    }
}
