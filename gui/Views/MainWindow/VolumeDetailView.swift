import SwiftUI

/// 主窗口右侧卷详细信息与真实操作中心
public struct VolumeDetailView: View {
    @Binding public var partition: DiskPartition
    @ObservedObject public var diskOpController: DiskOperationController
    public var onMount: () -> Void
    public var onUnmount: () -> Void
    public var onOpenFinder: () -> Void
    public var onRefresh: () -> Void

    @State private var showingEraseSheet: Bool = false
    @State private var showingVerifySheet: Bool = false
    @State private var showingRenameSheet: Bool = false
    @Environment(\.locale) private var locale

    private var isChinese: Bool {
        locale.identifier.hasPrefix("zh")
    }

    @MainActor
    public init(
        partition: Binding<DiskPartition>,
        diskOpController: DiskOperationController,
        onMount: @escaping () -> Void = {},
        onUnmount: @escaping () -> Void = {},
        onOpenFinder: @escaping () -> Void = {},
        onRefresh: @escaping () -> Void = {}
    ) {
        self._partition = partition
        self.diskOpController = diskOpController
        self.onMount = onMount
        self.onUnmount = onUnmount
        self.onOpenFinder = onOpenFinder
        self.onRefresh = onRefresh
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerCard

                if partition.mountedByAppleReadOnlyNTFS {
                    systemReadOnlyGuideBanner
                } else if partition.isDirty {
                    dirtyWarningBanner
                }

                if let opError = diskOpController.lastErrorMessage, !opError.isEmpty {
                    operationErrorBanner(opError)
                }

                VolumeActionBarView(
                    partition: partition,
                    onMount: onMount,
                    onUnmount: onUnmount,
                    onOpenFinder: onOpenFinder,
                    onOpenDiskUtility: { diskOpController.openSystemDiskUtility() },
                    onVerifyRepair: { showingVerifySheet = true },
                    onErase: { showingEraseSheet = true }
                )

                PartitionMapVisualizerView(partition: partition)

                VolumeCapacityChartView(partition: partition)

                ThroughputVisualizerView(
                    bsdName: partition.bsdName,
                    isMounted: partition.isMounted
                )

                VolumeAttributesView(partition: partition)

                VolumePreferencesView(
                    partition: $partition,
                    onSpotlightToggled: { disableRequest in
                        let succeeded = diskOpController.toggleSpotlight(
                            partition: partition,
                            disable: disableRequest,
                            isChinese: isChinese
                        )
                        if succeeded {
                            partition.spotlightDisabled = disableRequest
                        }
                        return succeeded
                    }
                )
            }
            .padding(20)
        }
        .background(Color.ntfsMainBackground)
        .sheet(isPresented: $showingEraseSheet) {
            EraseVolumeSheet(
                partition: partition,
                diskOpController: diskOpController,
                onDismiss: { showingEraseSheet = false }
            )
        }
        .sheet(isPresented: $showingVerifySheet) {
            VerifyRepairSheet(
                partition: partition,
                diskOpController: diskOpController,
                onDismiss: { showingVerifySheet = false }
            )
        }
        .sheet(isPresented: $showingRenameSheet) {
            RenameVolumeSheet(
                partition: partition,
                diskOpController: diskOpController,
                onRenameConfirmed: { newName in
                    let targetPartition = partition
                    let ok = await diskOpController.renameVolume(
                        partition: targetPartition,
                        newLabel: newName,
                        isChinese: isChinese
                    )
                    if ok {
                        partition.label = newName
                        onRefresh()
                    }
                    return ok
                },
                onDismiss: { showingRenameSheet = false }
            )
        }
    }

    private var headerCard: some View {
        HStack(alignment: .center, spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(iconBackgroundColor)
                    .frame(width: 56, height: 56)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(iconColor.opacity(0.2), lineWidth: 1)
                    )

                Image(systemName: iconName)
                    .font(.system(size: 28))
                    .foregroundColor(iconColor)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(partition.label)
                        .font(.system(size: 22, weight: .bold))
                        .accessibilityIdentifier("volume_detail_title")

                    Button(action: { showingRenameSheet = true }) {
                        Image(systemName: "pencil.circle.fill")
                            .font(.system(size: 16))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("rename_tooltip", isChinese: isChinese))
                    .disabled(partition.isInternal || !partition.isMounted || partition.isReadOnly)
                    .accessibilityIdentifier("volume_rename_button")
                }

                HStack(spacing: 8) {
                    Text("\(partition.fileSystem.rawValue) \(L10n.tr("volume_suffix", isChinese: isChinese))")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.primary)

                    Text("·")
                        .foregroundColor(.secondary)

                    Text("/dev/\(partition.bsdName)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.secondary)

                    Text("·")
                        .foregroundColor(.secondary)

                    HStack(spacing: 4) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 10))
                        Text(partition.busProtocol.rawValue)
                    }
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.ntfsBadgeBackground)
                    .clipShape(Capsule())
                }
            }

            Spacer()

            HStack(spacing: 6) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 8, height: 8)
                Text(statusText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(statusDotColor)
                    .accessibilityIdentifier("volume_detail_status")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(statusDotColor.opacity(0.12))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(statusDotColor.opacity(0.25), lineWidth: 1)
            )
        }
        .padding(18)
        .ntfsCardStyle(cornerRadius: 14, padding: 0)
    }

    private var systemReadOnlyGuideBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield.fill")
                .foregroundColor(Color.ntfsOrange)
                .font(.system(size: 20))

            VStack(alignment: .leading, spacing: 2) {
                Text(isChinese ? "当前正由 macOS 原生只读驱动装载" : "Mounted by macOS Built-in Read-Only Driver")
                    .font(.system(size: 13, weight: .semibold))
                Text(isChinese
                     ? "若您在启用 THLNTFS 扩展前已接入该磁盘，请点击“卸载”安全推出设备后重新拔插，系统将自动切换至 THLNTFS 沙箱读写模式。"
                     : "If connected before enabling THLNTFS, click Unmount to safely eject the drive and reconnect it to switch to native Read/Write mode.")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .background(Color.ntfsOrange.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.ntfsOrange.opacity(0.35), lineWidth: 1)
        )
    }

    private var dirtyWarningBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(Color.ntfsYellow)
                .font(.system(size: 22))

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.tr("dirty_warning_title", isChinese: isChinese))
                    .font(.system(size: 13, weight: .semibold))
                Text(L10n.tr("dirty_warning_banner", isChinese: isChinese))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            Spacer()

            Button(isChinese ? "打开磁盘工具" : "Disk Utility") {
                diskOpController.openSystemDiskUtility()
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.ntfsBlue)
            .controlSize(.small)
        }
        .padding(14)
        .background(Color.ntfsYellow.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.ntfsYellow.opacity(0.35), lineWidth: 1)
        )
    }

    private func operationErrorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundColor(Color.ntfsRed)
            Text(message)
                .font(.system(size: 11.5))
                .foregroundColor(.primary)
            Spacer()
            Button(isChinese ? "关闭" : "Dismiss") {
                diskOpController.lastErrorMessage = nil
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(10)
        .background(Color.ntfsRed.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var iconName: String {
        if partition.isInternal {
            return "internaldrive"
        }
        switch partition.busProtocol {
        case .thunderbolt:
            return "bolt.horizontal.fill"
        default:
            return "externaldrive.fill"
        }
    }

    private var iconColor: Color {
        if partition.fileSystem.isNTFS {
            return Color.ntfsBlue
        } else if partition.isInternal {
            return .secondary
        } else {
            return Color.ntfsPurple
        }
    }

    private var iconBackgroundColor: Color {
        iconColor.opacity(0.12)
    }

    private var statusDotColor: Color {
        if !partition.isMounted {
            return .secondary
        }
        if partition.isDirty {
            return Color.ntfsYellow
        }
        if partition.isReadOnly {
            return Color.ntfsOrange
        }
        return Color.ntfsGreen
    }

    private var statusText: String {
        if !partition.isMounted {
            return L10n.tr("status_unmounted", isChinese: isChinese)
        }
        if partition.isDirty {
            return L10n.tr("status_dirty_readonly", isChinese: isChinese)
        }
        if partition.isReadOnly {
            return L10n.tr("status_readonly_mounted", isChinese: isChinese)
        }
        return L10n.tr("status_normal_rw", isChinese: isChinese)
    }
}
